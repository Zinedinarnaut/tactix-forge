import XCTest
import AppKit
import TACTIXForgeEngine
@testable import TACTIXForge

final class WorkspaceTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("TACTIX Forge fixture \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @MainActor private func document(_ source: String) async throws -> Document {
        let url = root.appendingPathComponent("File.txt")
        try source.write(to: url, atomically: true, encoding: .utf8)
        return Document(url, file: try await DocumentIO().load(url), language: nil)
    }

    @MainActor func testSplitEditsUndoRedoAndSnapshot() async throws {
        let doc = try await document("A🌐\r\nB")
        let workspace = Workspace()
        let tab = workspace.pane.show(doc)
        tab.setCursor(3)
        workspace.split()
        let second = try XCTUnwrap(workspace.tab)
        XCTAssertTrue(tab !== second && tab.doc === second.doc)
        let snapshot = try doc.buffer.snapshot()
        doc.undo.groupsByEvent = false
        doc.undo.beginUndoGrouping()
        XCTAssertTrue(doc.edit(NSRange(location: 1, length: 2), text: "x", source: second))
        doc.undo.endUndoGrouping()
        XCTAssertTrue(doc.dirty)
        XCTAssertEqual(tab.column, 2)
        XCTAssertEqual(doc.buffer.row(0), "Ax")
        XCTAssertEqual(doc.buffer.start(1), 4)
        XCTAssertEqual(String(decoding: try snapshot.data(), as: UTF8.self), "A🌐\r\nB")
        doc.undo.undo()
        XCTAssertFalse(doc.dirty)
        XCTAssertEqual(doc.buffer.text(), String(decoding: try snapshot.data(), as: UTF8.self))
        doc.undo.redo()
        XCTAssertEqual(doc.buffer.text(), "Ax\r\nB")
        workspace.split()
        XCTAssertEqual(workspace.panes.count, 1)
        XCTAssertEqual(workspace.pane.tabs.count, 1)
        workspace.save()
        while doc.saving { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(try String(contentsOf: doc.url, encoding: .utf8), "Ax\r\nB")
        XCTAssertFalse(doc.dirty)
        XCTAssertNil(workspace.message)
    }

    @MainActor func testSaveProtectsExternalChange() async throws {
        let workspace = Workspace(), doc = try await document("original")
        let tab = workspace.pane.show(doc)
        XCTAssertTrue(doc.edit(NSRange(location: 8, length: 0), text: "!", source: tab))
        try "changed elsewhere".write(to: doc.url, atomically: true, encoding: .utf8)
        workspace.save()
        while doc.saving { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(doc.dirty)
        XCTAssertNotNil(workspace.message)
        XCTAssertEqual(try String(contentsOf: doc.url, encoding: .utf8), "changed elsewhere")
    }

    @MainActor func testMarkedTextAndComposedCharacterDeletion() async throws {
        let tab = EditorTab(try await document(""))
        let view = try XCTUnwrap(CodeView(tab: tab, activate: {}))
        let selection = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: selection)
        view.insertText("你", replacementRange: selection)
        view.insertText("👩🏾‍🔧", replacementRange: selection)
        XCTAssertEqual(tab.doc.buffer.text(), "你👩🏾‍🔧")
        XCTAssertFalse(view.hasMarkedText())
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                  timestamp: 0, windowNumber: 0, context: nil, characters: "\u{7f}",
                                  charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
        view.handleKey(event)
        XCTAssertEqual(tab.doc.buffer.text(), "你")
        XCTAssertEqual(tab.column, 1)
    }

    @MainActor func testInputRejectsPartialGraphemesAndHandlesCRLF() async throws {
        let tab = EditorTab(try await document("e\u{301}\r\n🌐"))
        let view = try XCTUnwrap(CodeView(tab: tab, activate: {}))
        for index in [1, 3, 5, NSNotFound] {
            view.setAccessibilitySelectedTextRange(NSRange(location: index, length: 0))
            XCTAssertEqual(tab.selection.head, 0)
        }
        XCTAssertNil(view.attributedSubstring(forProposedRange: .init(location: 5, length: 0), actualRange: nil))
        view.setAccessibilitySelectedTextRange(.init(location: 2, length: 2))
        XCTAssertEqual(view.accessibilitySelectedText(), "\r\n")
        let left = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                  timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                  charactersIgnoringModifiers: "", isARepeat: false, keyCode: 123))
        tab.setCursor(3)
        view.handleKey(left)
        XCTAssertEqual(tab.selection.head, 2)
        view.handleKey(left)
        XCTAssertEqual(tab.selection.head, 0)
    }

    @MainActor func testEditorInterpretsKeyEvents() async throws {
        _ = NSApplication.shared
        let tab = EditorTab(try await document("let value = 1\n"))
        let view = try XCTUnwrap(CodeView(tab: tab, activate: {}))
        // Use an offscreen key view to exercise AppKit's actual text input system.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 230),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        XCTAssertTrue(window.makeFirstResponder(view))
        defer { window.makeFirstResponder(nil); window.contentView = nil }
        tab.setCursor(tab.doc.buffer.length)
        for (text, key): (String, UInt16) in [("l", 37), ("e", 14), ("t", 17), (" ", 49),
                                               ("x", 7), (" ", 49), ("=", 24)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: key))
            view.keyDown(with: event)
        }
        XCTAssertEqual(tab.doc.buffer.text(), "let value = 1\nlet x =")
        XCTAssertEqual(tab.line, 1)
        XCTAssertEqual(tab.column, 7)
        XCTAssertTrue(tab.doc.dirty)
    }

    func testIndexAndSearchUTF16() throws {
        let url = root.appendingPathComponent("Notes 🎨.txt")
        try "🌏 const\nCONST".write(to: url, atomically: true, encoding: .utf8)
        let files = try ProjectIndex.files(in: root)
        XCTAssertEqual(files, [url.lastPathComponent])
        XCTAssertEqual(FileNode.build(files).first?.id, files.first)
        let hits = try ProjectIndex.search("const", in: root)
        XCTAssertEqual(hits.map(\.line), [0, 1])
        XCTAssertEqual(hits.map(\.column), [3, 0])
    }

    func testGitPathspecIsLiteralAndReversible() throws {
        let initRepo = Process()
        initRepo.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        initRepo.arguments = ["init", "-q", root.path]
        try initRepo.run()
        initRepo.waitUntilExit()
        XCTAssertEqual(initRepo.terminationStatus, 0)
        let file = "a [xy].txt"
        for name in [file, "a x.txt"] {
            try "one\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let state = try GitState.load(root)
        XCTAssertEqual(state.changes.count, 2)
        try state.setStaged(true, path: file)
        let changes = try GitState.load(root).changes
        XCTAssertEqual(changes.filter(\.staged).map(\.path), [file])
        XCTAssertTrue(try state.diff(XCTUnwrap(changes.first(where: \.staged)), staged: true).contains("+one"))
        try state.setStaged(false, path: file)
        XCTAssertFalse(try GitState.load(root).changes.contains(where: \.staged))
    }

    @MainActor func testTerminalHasPTYAndProjectDirectory() async throws {
        let session = TerminalSession()
        defer { session.stop() }
        let view = session.connect(at: root)
        XCTAssertEqual(isatty(view.process.childfd), 1)
        XCTAssertTrue(view === session.connect(at: root))
        let output = root.appendingPathComponent("probe.txt")
        let command = "test -t 0 && test -t 1 && pwd -P > probe.txt\r"
        view.process.send(data: Array(command.utf8)[...])
        for _ in 0..<150 {
            if FileManager.default.fileExists(atPath: output.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let working = try String(contentsOf: output, encoding: .utf8).trimmingCharacters(in: .newlines)
        // macOS may report /private/var and /var for the same directory.
        XCTAssertEqual(try FileStamp(URL(fileURLWithPath: working)).inode, try FileStamp(root).inode)
        let pid = view.process.shellPid
        session.stop()
        for _ in 0..<100 {
            if kill(pid, 0) == -1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }
}
