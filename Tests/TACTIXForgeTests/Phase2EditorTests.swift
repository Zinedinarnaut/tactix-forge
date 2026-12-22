import AppKit
import TACTIXForgeEngine
import XCTest
@testable import TACTIXForge

final class Phase2EditorTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TACTIXForge-Edit-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @MainActor private func open(_ contents: String, ext: String = "txt") async throws -> CodeView {
        _ = NSApplication.shared
        let url = root.appendingPathComponent("Test.\(ext)")
        try Data(contents.utf8).write(to: url)
        let doc = Document(url, file: try await DocumentIO().load(url), language: nil)
        let view = try XCTUnwrap(CodeView(tab: EditorTab(doc), activate: {}))
        view.frame = NSRect(x: 0, y: 0, width: 720, height: 320)
        return view
    }

    @MainActor private func event(_ key: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: text,
                                     charactersIgnoringModifiers: text, isARepeat: false, keyCode: key))
    }

    @MainActor private func waitFor(_ condition: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < until else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @MainActor func testMultipleCaretsUndoRedoAndObserverPane() async throws {
        let view = try await open("😃 cat cat\ncat")
        let tab = view.tab, observer = EditorTab(view.tab.doc)
        let doc = tab.doc, revision = doc.revision
        observer.setCursor(doc.buffer.length)
        tab.selections = [TextSelection(.init(location: 7, length: 3)),
                          TextSelection(.init(location: 3, length: 3)),
                          TextSelection(.init(location: 11, length: 3))]
        let selected = tab.selections
        let rows = view.renderRows(y: 0, focused: true, blink: true).rows
        XCTAssertEqual(rows[0].extraCarets, [6])
        XCTAssertEqual(rows[0].extraSelections, [.init(location: 3, length: 3)])
        XCTAssertEqual(rows[1].extraCarets, [3])
        doc.undo.groupsByEvent = false
        doc.undo.beginUndoGrouping()
        view.insertText("🐈", replacementRange: NSRange(location: NSNotFound, length: 0))
        doc.undo.endUndoGrouping()
        XCTAssertEqual(doc.revision, revision + 1)
        XCTAssertEqual(doc.buffer.text(), "😃 🐈 🐈\n🐈")
        XCTAssertEqual(tab.selections.map(\.head), [8, 5, 11])
        XCTAssertEqual(observer.selection, .caret(11))
        doc.undo.undo()
        XCTAssertEqual(doc.buffer.text(), "😃 cat cat\ncat")
        XCTAssertEqual(tab.selections, selected)
        XCTAssertEqual(observer.selection, .caret(14))
        XCTAssertFalse(doc.dirty)
        XCTAssertFalse(doc.undo.canUndo)
        doc.undo.redo()
        XCTAssertEqual(tab.selections.map(\.head), [8, 5, 11])
        XCTAssertEqual(doc.buffer.text(), "😃 🐈 🐈\n🐈")
    }

    @MainActor func testRectangleUsesVisualColumnsAndDistributesPaste() async throws {
        let view = try await open("one\ntwo\nsix")
        let a = view.point(at: 1), b = view.point(at: 10)
        view.rectangle(from: a, to: b)
        XCTAssertEqual(view.tab.selections.map(\.range.location), [9, 1, 5])
        view.pasteAtSelections("A\r\nB\r\nC")
        XCTAssertEqual(view.buffer.text(), "oAe\ntBo\nsCx")
        try view.handleKey(event(53))
        XCTAssertEqual(view.tab.selections, [.caret(10)])
    }

    @MainActor func testOverlapsNormalizeAndInvalidEditsDoNotChangeHistory() async throws {
        let view = try await open("one two")
        let doc = view.tab.doc
        view.tab.selections = [.caret(2), .init(anchor: 0, head: 3), .caret(7), .caret(7)]
        XCTAssertEqual(view.tab.selections, [.init(anchor: 0, head: 3), .caret(7)])
        let edits = [BufferEdit(range: .init(location: 0, length: 3), text: "z"),
                     BufferEdit(range: .init(location: 1, length: 2), text: "x")]
        XCTAssertFalse(doc.editBatch(edits, source: view.tab))
        XCTAssertEqual(view.buffer.text(), "one two")
        XCTAssertFalse(doc.undo.canUndo)
        XCTAssertFalse(doc.dirty)
    }

    @MainActor func testOccurrenceSelectionCompositionAndGraphemeDelete() async throws {
        let view = try await open("café café\r\ncafé")
        let tab = view.tab
        tab.selectOccurrences(all: false)
        XCTAssertEqual(tab.selection.range, .init(location: 0, length: 4))
        tab.selectOccurrences(all: false)
        try await waitFor { tab.selections.count == 2 }
        tab.selectOccurrences(all: true)
        try await waitFor { tab.selections.count == 3 }
        view.insertEverywhere("👩🏾‍🔧")
        try view.handleKey(event(51))
        XCTAssertEqual(view.buffer.text(), " \r\n")
        let missing = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("ni", selectedRange: .init(location: 2, length: 0), replacementRange: missing)
        view.insertText("你", replacementRange: missing)
        XCTAssertEqual(tab.selections.count, 1)
        XCTAssertEqual(view.buffer.text(), " 你\r\n")
    }

    @MainActor func testFoldingGutterMappingsAndBracketJump() async throws {
        let view = try await open("func main() {\n    let s = \"}\"\n    print(s)\n}\nmain()", ext: "swift")
        let tab = view.tab
        try await waitFor { tab.doc.currentOutline.blocks[0] == 3 }
        XCTAssertEqual(tab.doc.currentOutline.enclosing(2)?.first, 0)
        tab.setCursor(view.buffer.end(0) - 1)
        XCTAssertEqual(view.viewport().rows[0].brackets.count, 1)
        tab.jumpToBracket()
        XCTAssertEqual(tab.line, 3)
        tab.toggleFold(at: 0)
        let rows = view.viewport().rows
        XCTAssertEqual(rows.map(\.number), [1,4,5])
        XCTAssertTrue(rows[0].folded)
        XCTAssertEqual(view.position(at: view.point(at: view.buffer.start(3))), view.buffer.start(3))
        tab.expandAll()
        XCTAssertEqual(view.viewport().rows.map(\.number), [1,2,3,4,5])
    }

    @MainActor func testMillionColumnLineIsWindowedAndEditableAtEnd() async throws {
        let view = try await open(String(repeating: "a", count: 1_000_000))
        let tab = view.tab
        tab.setCursor(1_000_000)
        view.update(revision: tab.doc.revision, selection: tab.selection, focus: nil, reveal: tab.revealRequest,
                    diagnostics: [], popup: false)
        let last = try XCTUnwrap(view.viewport().rows.first)
        XCTAssertEqual(last.logicalColumns, 1_000_000)
        XCTAssertLessThan(last.text.count, 512)
        XCTAssertGreaterThan(last.columnBase, 999_500)
        XCTAssertEqual(view.position(at: view.point(at: 999_998)), 999_998)
        try view.handleKey(event(51))
        XCTAssertEqual(view.buffer.length, 999_999)
    }

    @MainActor func testFoldsAreRemappedOutsideEditsAndRevealedInside() async throws {
        let view = try await open("// before\nfunc f() {\n    print(1)\n}\nf()", ext: "swift")
        let doc = view.tab.doc
        let other = EditorTab(doc)
        try await waitFor { doc.currentOutline.blocks[1] == 3 }
        view.tab.toggleFold(at: 1)
        XCTAssertTrue(doc.edit(.init(location: 0, length: 0), text: "// first\n", source: other))
        XCTAssertTrue(view.tab.folds.collapsed(2))
        XCTAssertEqual(view.viewport().rows.map(\.number), [1,2,3,5,6])
        XCTAssertTrue(doc.edit(.init(location: view.buffer.start(3), length: 0), text: " ", source: other))
        XCTAssertTrue(view.tab.folds.isEmpty)
    }

    @MainActor func testAccessibilityMultipleRangesAndOutdentBeforeSurrogate() async throws {
        let view = try await open("   🐈\ne\u{301}x")
        let ranges = [NSRange(location: 3, length: 2), NSRange(location: 6, length: 2)]
        view.setAccessibilitySelectedTextRanges(ranges.map(NSValue.init(range:)))
        XCTAssertEqual(view.accessibilitySelectedTextRanges()?.map(\.rangeValue), ranges)
        view.setAccessibilitySelectedTextRange(.init(location: 7, length: 0))
        XCTAssertEqual(view.tab.selections.map(\.range), ranges)
        view.indentLines(outdent: true)
        XCTAssertEqual(view.buffer.text(), "🐈\ne\u{301}x")
        XCTAssertEqual(view.step(from: 5, forward: false), 3)
    }

    @MainActor func testFindReplaceUsesCurrentRevisionAndRestoresOnUndo() async throws {
        let view = try await open("🦊 old old OLD")
        let tab = view.tab, doc = view.tab.doc
        tab.presentFind(replace: true)
        let session = try XCTUnwrap(tab.find)
        session.query = "old"
        session.replacement = "new!"
        session.refresh(for: tab)
        try await waitFor { !session.searching }
        XCTAssertEqual(session.results.count, 2)
        XCTAssertEqual(view.viewport().rows.first?.matches, session.results)
        doc.undo.groupsByEvent = false
        doc.undo.beginUndoGrouping()
        session.replace(tab, all: true)
        doc.undo.endUndoGrouping()
        XCTAssertEqual(doc.buffer.text(), "🦊 new! new! OLD")
        XCTAssertFalse(session.hasResults)
        XCTAssertEqual(view.viewport().rows.first?.matches, [])
        doc.undo.undo()
        XCTAssertEqual(doc.buffer.text(), "🦊 old old OLD")
        XCTAssertFalse(doc.dirty)
        session.close(tab)
    }

    @MainActor func testIdentifierMotionAndWordSelectionUseGraphemes() async throws {
        let view = try await open("abc  de.f\n  𐐀e\u{301}_x")
        XCTAssertEqual(view.wordStep(from: 0, forward: true, modal: true), 5)
        XCTAssertEqual(view.wordStep(from: 5, forward: true, modal: true), 7)
        XCTAssertEqual(view.wordStep(from: 8, forward: true, modal: true), 12)
        XCTAssertEqual(view.wordStep(from: 12, forward: false, modal: true), 8)
        XCTAssertEqual(view.word(at: 14), .init(location: 12, length: 6))
        XCTAssertEqual(view.step(from: 12, forward: true, word: true), 18)
        XCTAssertEqual(view.step(from: 18, forward: false, word: true), 12)
    }

    @MainActor func testIndentationCommentsAndVimModes() async throws {
        let view = try await open("{}\r\n{}", ext: "rs")
        view.tab.selections = [.caret(1),.caret(5)]
        view.insertIndentedLine()
        XCTAssertEqual(view.buffer.text(), "{\r\n    \r\n}\r\n{\r\n    \r\n}")
        XCTAssertEqual(view.tab.selections.map(\.head), [7,19])
        view.selectAll(nil)
        view.toggleComment()
        XCTAssertTrue(view.buffer.text().hasPrefix("// {"))
        view.toggleComment()
        XCTAssertTrue(view.buffer.text().hasPrefix("{\r\n"))
        view.tab.setCursor(0)
        view.configure(size: 14, indent: 4, dark: false, vim: true)
        try view.handleKey(event(38, "j"))
        XCTAssertEqual(view.tab.line, 1)
        try view.handleKey(event(34, "i"))
        XCTAssertEqual(view.tab.mode, .insert)
        try view.handleKey(event(53))
        XCTAssertEqual(view.tab.mode, .normal)
    }
}
