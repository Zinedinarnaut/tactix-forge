import Foundation
import TACTIXForgeEngine
import XCTest
@testable import TACTIXForge

final class ProjectTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("TACTIXForge-Project-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        suite = "TACTIXForge.ProjectTests.\(UUID())"
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func workspace() throws -> Workspace {
        Workspace(preferences: try XCTUnwrap(UserDefaults(suiteName: suite)), servicesEnabled: false)
    }

    @MainActor private func waitUntil(_ message: String, _ ready: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(8)
        while !ready() {
            if ContinuousClock.now > until {
                XCTFail(message)
                throw CocoaError(.fileReadUnknown)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func put(_ content: String, _ name: String) throws -> URL {
        let file = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file, options: .atomic)
        return file
    }

    @MainActor func testMonitorRefreshesNestedFilesAndReconcilesBothPanes() async throws {
        let url = try put("123456\nsecond\n", "Sources/Main.txt")
        let w = try workspace()
        defer { w.shutdown() }
        // Opening a file directly adopts its parent as the project root.
        // Choose the enclosing fixture explicitly to verify recursive events.
        await w.open(root).value
        await w.open(url).value
        try await waitUntil("Initial scan") { !w.indexing }
        XCTAssertFalse(w.monitorUnavailable)
        let first = try XCTUnwrap(w.tab)
        first.isPinned = true
        first.selections = [.caret(2), .caret(5)]
        w.splitBelow()
        XCTAssertTrue(w.verticalSplit)
        XCTAssertEqual(w.tab?.selections, first.selections)
        XCTAssertTrue(w.tab?.isPinned == true)
        w.split()
        XCTAssertFalse(w.verticalSplit)
        XCTAssertEqual(w.panes.count, 2)
        w.tab?.setCursor(0)
        let nested = try put("new", "Sources/sub/File.txt")
        try await waitUntil("File creation") { w.files.contains("Sources/sub/File.txt") }
        try FileManager.default.removeItem(at: nested)
        _ = try put("🌐\n", "Sources/Main.txt")
        try await waitUntil("Remove and clean external reload") {
            !w.files.contains("Sources/sub/File.txt") && w.tab?.doc.buffer.text() == "🌐\n"
        }
        XCTAssertTrue(w.panes[0].current?.doc === w.panes[1].current?.doc)
        XCTAssertEqual(w.panes[0].current?.selection.head, 2)
        XCTAssertTrue(w.panes[0].current?.isPinned == true)
        XCTAssertEqual(w.tab?.selection.head, 0)
        XCTAssertFalse(w.dirty)
        XCTAssertTrue(w.externalChanges.isEmpty)
        w.split()
        XCTAssertEqual(w.panes.count, 1)
    }

    @MainActor func testDirtyDocumentAndOriginalSaveStampSurviveExternalWrite() async throws {
        let url = try put("a", "text.txt")
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(url).value
        let tab = try XCTUnwrap(w.tab)
        try await waitUntil("Initial scan") { !w.indexing }
        XCTAssertTrue(tab.doc.edit(NSRange(location: 1, length: 0), text: "b", source: tab))
        w.save()
        try await waitUntil("Our save") { !tab.doc.saving }
        let stamp = tab.doc.stamp
        XCTAssertTrue(tab.doc.edit(NSRange(location: 2, length: 0), text: "c", source: tab))
        _ = try put("marker", "marker.txt")
        try await waitUntil("Watcher processes own save") { w.files.contains("marker.txt") }
        XCTAssertTrue(w.externalChanges.isEmpty)
        XCTAssertTrue(w.tab === tab)
        _ = try put("changed", "text.txt")
        try await waitUntil("External change warning") { w.externalChanges[url] != nil }
        XCTAssertEqual(tab.doc.stamp, stamp)
        XCTAssertEqual(tab.doc.buffer.text(), "abc")
        w.save()
        try await waitUntil("Conflict") { !tab.doc.saving }
        XCTAssertTrue(tab.doc.dirty)
        XCTAssertNotNil(w.message)
        XCTAssertEqual(try Data(contentsOf: url), Data("changed".utf8))
    }

    @MainActor func testWorkspaceExclusionsPersistAndApplyBeforeSearchLimit() async throws {
        _ = try put(String(repeating: "hello\n", count: 520), "build/test.txt")
        _ = try put("\u{feff}🌐 HELLO\r\n", "build-more/test.txt")
        _ = try put("hello", ".build/test.txt")
        let w = try workspace()
        await w.open(root).value
        w.setExcluded("build", excluded: true)
        w.search = "hello"
        w.find()
        try await waitUntil("Excluded scan") { !w.searching && !w.indexing }
        XCTAssertEqual(w.files, ["build-more/test.txt"])
        XCTAssertEqual(w.matches.count, 1)
        XCTAssertEqual(w.matches.first?.matched, "HELLO")
        XCTAssertEqual(w.matches.first?.column, 3)
        w.shutdown()
        let restored = try workspace()
        defer { restored.shutdown() }
        await restored.open(root).value
        XCTAssertEqual(restored.excludedFolders, ["build"])
        restored.setExcluded("build", excluded: false)
        try await waitUntil("Restore folder") { !restored.indexing }
        XCTAssertEqual(Set(restored.files), ["build/test.txt", "build-more/test.txt"])
        await restored.open(root.appendingPathComponent("build")).value
        XCTAssertTrue(restored.excludedFolders.isEmpty)
    }

    @MainActor func testRemovedFileKeepsItsOpenCopyUntilRecreated() async throws {
        let url = try put("mine", "File.txt")
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(url).value
        try await waitUntil("Initial scan") { !w.indexing }
        try FileManager.default.removeItem(at: url)
        try await waitUntil("Removal") { w.externalChanges[url] != nil && w.files.isEmpty }
        XCTAssertEqual(w.tab?.doc.buffer.text(), "mine")
        _ = try put("back", "File.txt")
        try await waitUntil("Restore") { w.tab?.doc.buffer.text() == "back" }
        XCTAssertTrue(w.externalChanges.isEmpty)
    }

    @MainActor func testReviewedReplacementsStayUnsavedAndSkipStaleOrDirtyFiles() async throws {
        let a = try put("\u{feff}🌐 One ONE\r\n", "a.txt")
        let b = try put("one", "b.txt")
        let c = try put("one", "c.txt")
        let d = try put("one", "d.txt")
        let e = try put("one", "e.txt")
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(b).value
        let tab = try XCTUnwrap(w.tab)
        let hits = try ProjectIndex.search("one", in: root)
        let plan = await ProjectReplacement.prepare(root: root, query: "one", text: "2", hits: hits)
        XCTAssertEqual(plan.files.count, 5)
        XCTAssertTrue(tab.doc.edit(NSRange(location: 3, length: 0), text: "!", source: tab))
        _ = try put("one changed", "c.txt")
        let skipped = await w.applyReplacement(plan, selected: ["a.txt", "b.txt", "c.txt", "d.txt"])
        XCTAssertEqual(skipped, ["b.txt", "c.txt"])
        let edited = try XCTUnwrap(w.docs[a])
        XCTAssertEqual(edited.buffer.text(), "🌐 2 2\r\n")
        XCTAssertTrue(edited.dirty)
        XCTAssertTrue(edited.hasBOM)
        XCTAssertEqual(w.docs[d]?.buffer.text(), "2")
        XCTAssertEqual(w.docs[b]?.buffer.text(), "one!")
        XCTAssertNil(w.docs[c])
        XCTAssertNil(w.docs[e])
        XCTAssertEqual(try Data(contentsOf: a), Data("\u{feff}🌐 One ONE\r\n".utf8))
        XCTAssertEqual(try Data(contentsOf: d), Data("one".utf8))
        edited.undo.undo()
        XCTAssertFalse(edited.dirty)
        XCTAssertEqual(edited.buffer.text(), "🌐 One ONE\r\n")
    }

    @MainActor func testStaleSearchAndNewExclusionsCannotApplyOldRanges() async throws {
        _ = try put("needle", "first.txt")
        _ = try put("needle", "second/File.txt")
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(root).value
        let hits = try ProjectIndex.search("needle", in: root)
        _ = try put("xxxxxx", "first.txt")
        let plan = await ProjectReplacement.prepare(root: root, query: "needle", text: "", hits: hits)
        w.setExcluded("second", excluded: true)
        let skipped = await w.applyReplacement(plan, selected: Set(plan.files.map(\.path)))
        XCTAssertEqual(skipped, ["first.txt", "second/File.txt"])
        XCTAssertTrue(w.docs.isEmpty)
    }

    @MainActor func testNewFolderAppearsInTreeAndRenameCarriesNestedExclusions() async throws {
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(root).value
        try await w.createFolder(in: root, name: "Sources")
        let folder = root.appendingPathComponent("Sources", isDirectory: true)
        try await w.createFolder(in: folder, name: "Empty")
        try await waitUntil("Empty folder visible") {
            w.tree.first?.children?.first?.id == "Sources/Empty"
        }
        XCTAssertEqual(w.tree.first?.children?.first?.children?.count, 0)
        XCTAssertTrue(w.files.isEmpty)
        _ = try put("secret", "Sources/Hidden/File.txt")
        let item = try put("contents", "Sources/Old.txt")
        w.setExcluded("Sources/Hidden", excluded: true)
        try await w.rename(item, to: "New.txt", expecting: FileStamp(item))
        try await w.rename(folder, to: "Library", expecting: FileStamp(folder))
        try await waitUntil("Rename visible") { w.files == ["Library/New.txt"] }
        XCTAssertEqual(w.excludedFolders, ["Library/Hidden"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Library/New.txt")), Data("contents".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Library/Hidden/File.txt")), Data("secret".utf8))
    }

    @MainActor func testNavigatorRejectsCollisionsTraversalLinksAndStaleRenames() async throws {
        let old = try put("first", "Old.txt")
        let existing = try put("unrelated", "Sub/Keep.txt")
        let link = root.appendingPathComponent("Shortcut", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: existing.deletingLastPathComponent())
        let w = try workspace()
        defer { w.shutdown() }
        await w.open(root).value
        for name in ["Sub", "Sub/Child", "..", ".git", "Bad\nName"] {
            do {
                try await w.createFolder(in: root, name: name)
                XCTFail("Unexpectedly created \(name)")
            } catch {}
        }
        do {
            try await w.createFolder(in: link, name: "Child")
            XCTFail("Followed a link to create a folder")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Sub/Child").path))
        let stamp = try FileStamp(old)
        do {
            try await w.rename(old, to: "Sub", expecting: stamp)
            XCTFail("Replaced an existing directory")
        } catch {}
        do {
            try await w.rename(link, to: "Renamed", expecting: FileStamp(link))
            XCTFail("Renamed a symbolic link")
        } catch {}
        _ = try put("replaced", "Old.txt")
        do {
            try await w.rename(old, to: "Renamed.txt", expecting: stamp)
            XCTFail("Renamed a stale entry")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: old), Data("replaced".utf8))
        XCTAssertEqual(try Data(contentsOf: existing), Data("unrelated".utf8))
        XCTAssertEqual(try ProjectIndex.files(in: root), ["Old.txt", "Sub/Keep.txt"])
    }

    @MainActor func testRenameChecksPendingOpensAndEveryWindow() async throws {
        let file = try put("data", "Sub/File.txt")
        let folder = file.deletingLastPathComponent()
        let stamp = try FileStamp(folder)
        let w = try workspace(), other = try workspace()
        defer { w.shutdown(); other.shutdown() }
        await w.open(root).value
        @MainActor func assertBusy(_ reason: String) async {
            XCTAssertTrue(WorkspaceRegistry.inUse(folder), reason)
            do {
                try await w.rename(folder, to: "Moved", expecting: stamp)
                XCTFail(reason)
            } catch {
                guard case NavigatorFileError.busy = error else {
                    return XCTFail("Unexpected rename failure: \(error)")
                }
            }
        }
        do {
            let reservation = try WorkspaceRegistry.reserve(file)
            defer { WorkspaceRegistry.release(reservation) }
            await assertBusy("Moved a file while a read was pending")
        }
        XCTAssertFalse(WorkspaceRegistry.inUse(folder))
        await other.open(root).value
        await other.open(file).value
        XCTAssertNotNil(other.docs[file])
        await assertBusy("Moved an open file in another window")
        await other.open(folder).value
        XCTAssertEqual(other.root, folder)
        await assertBusy("Moved an open workspace")
        other.shutdown()
        XCTAssertFalse(WorkspaceRegistry.all.contains { $0 === other })
        XCTAssertFalse(WorkspaceRegistry.inUse(folder))
        try await w.rename(folder, to: "Moved", expecting: stamp)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Moved/File.txt")), Data("data".utf8))
    }

    @MainActor func testDropValidationMultipleFilesAndSharedRecentProjects() async throws {
        let a = try put("A", "File A.txt")
        let b = try put("B", "Nested/File B.txt")
        let folder = b.deletingLastPathComponent()
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let w = Workspace(preferences: preferences, servicesEnabled: false)
        let other = Workspace(preferences: preferences, servicesEnabled: false)
        defer { w.shutdown(); other.shutdown() }
        try await w.openDropped([root])
        try await w.openDropped([a, b])
        XCTAssertEqual(w.pane.tabs.map { $0.doc.url }, [a, b])
        XCTAssertEqual(w.tab?.doc.url, b)
        let link = try XCTUnwrap(URL(string: "https://example.org/"))
        for invalid in [[folder, a], [a, folder], [link], []] {
            do {
                try await w.openDropped(invalid)
                XCTFail("Accepted an invalid drop")
            } catch NavigatorFileError.drop {}
        }
        XCTAssertEqual(w.root, root)
        XCTAssertEqual(w.docs.count, 2)
        try await other.openDropped([folder])
        XCTAssertEqual(w.recent, [folder.path, root.path])
        XCTAssertEqual(other.recent, w.recent)
        other.setExcluded("Example", excluded: true)
        XCTAssertTrue(w.excludedFolders.isEmpty)
        await other.open(root).value
        w.setExcluded("Nested", excluded: true)
        XCTAssertEqual(other.excludedFolders, ["Nested"])
        XCTAssertEqual(w.recent, [root.path, folder.path])
    }
}
