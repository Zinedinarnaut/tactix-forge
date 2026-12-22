import AppKit
import TACTIXForgeEngine
import XCTest
@testable import TACTIXForge

final class WindowTests: XCTestCase {
    private var root: URL!
    private let suite = "TACTIXForge.WindowTests.\(UUID())"
    private var preferences: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        preferences.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @MainActor func testFinderLaunchOpensAllFilesAndCloseReleasesWorkspace() async throws {
        let delegate = AppDelegate()
        let first = root.appendingPathComponent("First.txt")
        let second = root.appendingPathComponent("Second.txt")
        try "first".write(to: first, atomically: true, encoding: .utf8)
        try "second".write(to: second, atomically: true, encoding: .utf8)
        let scene = window()
        defer { scene.close() }
        delegate.application(NSApplication.shared, open: [first, second])
        XCTAssertNil(delegate.opening)
        let owner = Workspace(preferences: preferences, servicesEnabled: false)
        delegate.attach(owner, to: scene) { XCTFail("Files should share the initial window") }
        await delegate.opening?.value
        XCTAssertEqual(owner.pane.tabs.map { $0.doc.url }, [first, second])
        XCTAssertEqual(owner.tab?.doc.url, second)
        XCTAssertEqual(scene.tabbingMode, .disallowed)
        XCTAssertTrue(owner.window === scene)
        scene.close()
        XCTAssertNil(owner.window)
        XCTAssertFalse(WorkspaceRegistry.all.contains { $0 === owner })
    }

    @MainActor func testFinderFollowsWindowOrderAndPreservesLoadedProjects() async throws {
        let delegate = AppDelegate()
        let a = window(), b = window()
        let first = Workspace(preferences: preferences, servicesEnabled: false)
        let second = Workspace(preferences: preferences, servicesEnabled: false)
        defer { a.close(); b.close() }
        let loaded = root.appendingPathComponent("Loaded.txt")
        try "example".write(to: loaded, atomically: true, encoding: .utf8)
        let otherFile = root.appendingPathComponent("Other.txt")
        let otherFolder = root.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        var windowsRequested = 0
        delegate.attach(first, to: a) { windowsRequested += 1 }
        delegate.attach(second, to: b) { windowsRequested += 1 }
        await first.open(loaded).value
        XCTAssertTrue(delegate.destination(for: otherFile, windows: [b, a]) === second)
        XCTAssertTrue(delegate.destination(for: otherFile, windows: [a, b]) === first)
        XCTAssertTrue(delegate.destination(for: loaded, windows: [b, a]) === first)
        XCTAssertTrue(delegate.destination(for: root, windows: [b, a]) === first)
        XCTAssertTrue(delegate.destination(for: otherFolder, windows: [a, b]) === second)
        await second.open(otherFolder).value
        XCTAssertNil(delegate.destination(for: root.appendingPathComponent("Third", isDirectory: true),
                                          windows: [b, a]))
        delegate.application(NSApplication.shared, open: [root.appendingPathComponent("Third", isDirectory: true)])
        XCTAssertEqual(windowsRequested, 1)
        XCTAssertEqual(first.root, root)
        XCTAssertEqual(second.root, otherFolder)
        b.close()
        XCTAssertTrue(delegate.destination(for: otherFile, windows: [b, a]) === first)
    }

    @MainActor func testIndependentCopiesBlockQuitWhileSavingAndRejectStaleSave() async throws {
        let first = Workspace(preferences: preferences, servicesEnabled: false)
        let second = Workspace(preferences: preferences, servicesEnabled: false)
        defer { first.shutdown(); second.shutdown() }
        let url = root.appendingPathComponent("File.txt")
        try "original".write(to: url, atomically: true, encoding: .utf8)
        await first.open(url).value
        await second.open(url).value
        let a = try XCTUnwrap(first.tab), b = try XCTUnwrap(second.tab)
        XCTAssertFalse(a.doc === b.doc)
        XCTAssertTrue(a.doc.edit(.init(location: 0, length: 0), text: "saved ", source: a))
        XCTAssertTrue(b.doc.edit(.init(location: 0, length: 0), text: "mine ", source: b))
        Action.save.run(first)
        XCTAssertTrue(a.doc.saving)
        XCTAssertEqual(AppDelegate().applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertNotNil(first.message)
        while a.doc.saving { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(first.dirty)
        Action.close.run(first)
        XCTAssertNil(first.tab)
        XCTAssertTrue(second.tab === b)
        Action.save.run(second)
        while b.doc.saving { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(second.dirty)
        XCTAssertNotNil(second.message)
        XCTAssertEqual(b.doc.buffer.text(), "mine original")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "saved original")
    }
}
