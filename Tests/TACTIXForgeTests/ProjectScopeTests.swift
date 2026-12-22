import Foundation
import XCTest
import TACTIXForgeEngine
@testable import TACTIXForge

final class ProjectScopeTests: XCTestCase {
    @MainActor private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor func testDuplicateNamesAcrossWorkspaceRoots() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let parent = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(suite, isDirectory: true)
        let first = parent.appendingPathComponent("One/App", isDirectory: true)
        let second = parent.appendingPathComponent("Two/App", isDirectory: true)
        let workspace = Workspace(preferences: defaults, servicesEnabled: false)
        defer {
            workspace.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: parent)
        }
        for dir in [first, second] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("func example() {}\n".utf8).write(to: dir.appendingPathComponent("Test.swift"))
        }
        await workspace.open(first).value
        try await workspace.addFolder(second)
        try await waitFor { !workspace.indexing }
        XCTAssertEqual(Set(workspace.files), ["App/Test.swift", "App (2)/Test.swift"])
        let scope = workspace.scope, path = "App (2)/Test.swift"
        let url = second.appendingPathComponent("Test.swift")
        XCTAssertEqual(scope.url(for: path), url)
        XCTAssertNil(scope.url(for: "App/../Test.swift"))
        XCTAssertEqual(scope.path(for: url), path)
        let names = try await Task.detached { try scope.symbols("example", excluding: []) }.value
        XCTAssertEqual(Set(names.map(\.path)), Set(workspace.files))
        workspace.search = "example"
        workspace.find()
        try await waitFor { !workspace.searching }
        XCTAssertEqual(Set(workspace.matches.map(\.path)), Set(workspace.files))
        let plan = await ProjectReplacement.prepare(scope: scope, query: "example", text: "done", hits: workspace.matches)
        let skipped = await workspace.applyReplacement(plan, selected: [path])
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(workspace.docs[url]?.buffer.text(), "func done() {}\n")
        XCTAssertEqual(workspace.docs.count, 1)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "func example() {}\n")
        let added = second.appendingPathComponent("Extras", isDirectory: true)
        try FileManager.default.createDirectory(at: added, withIntermediateDirectories: false)
        try Data("testing".utf8).write(to: added.appendingPathComponent("New.txt"))
        try await waitFor { workspace.files.contains("App (2)/Extras/New.txt") }
        workspace.setExcluded("App (2)/Extras", excluded: true)
        try await waitFor { workspace.files.count == 2 }
        do {
            try await workspace.addFolder(added)
            XCTFail("Nested folder accepted twice")
        } catch ProjectFolderError.overlap {}
        workspace.detachFolder(second)
        try await waitFor { !workspace.indexing }
        XCTAssertEqual(workspace.files, ["Test.swift"])
        XCTAssertTrue(workspace.docs[url]?.dirty == true)
        let stale = await workspace.applyReplacement(plan, selected: ["App/Test.swift"])
        XCTAssertEqual(stale, ["App/Test.swift"])
        try await workspace.addFolder(second)
        XCTAssertEqual(workspace.excludedFolders, ["App (2)/Extras"])
    }
}
