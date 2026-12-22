import AppKit

extension CodeView: NSTextInputClient {
    func selectedRange() -> NSRange { tab.selection.range }
    func hasMarkedText() -> Bool { marked != nil }
    func markedRange() -> NSRange { marked ?? NSRange(location: NSNotFound, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        let location = max(0, min(buffer.length, range.location))
        actualRange?.pointee = NSRange(location: location, length: 0)
        let rect = NSRect(origin: point(at: location), size: CGSize(width: 1, height: lineHeight))
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return NSNotFound }
        return position(at: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard range.location >= 0, range.length >= 0, range.location <= buffer.length else { return nil }
        let r = NSRange(location: range.location, length: min(range.length, buffer.length - range.location))
        guard let text = try? buffer.read(r) else { return nil }
        actualRange?.pointee = r
        return NSAttributedString(string: text)
    }

    func unmarkText() { marked = nil }

    private func replace(_ value: Any, at range: NSRange) -> NSRange? {
        guard let string = (value as? NSAttributedString)?.string ?? value as? String else { return nil }
        let target = range.location == NSNotFound ? marked ?? selectedRange() : range
        guard tab.doc.edit(target, text: string, source: tab) else { NSSound.beep(); return nil }
        preferredX = nil
        needsDisplay = true
        return NSRange(location: target.location, length: string.utf16.count)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        // AppKit exposes a single marked range. Composition continues at the primary caret.
        if tab.selections.count > 1 { tab.selection = tab.selection }
        if let range = replace(string, at: replacementRange) {
            marked = range.length > 0 ? range : nil
            let p = range.location + max(0, min(range.length, selectedRange.location))
            let end = p + max(0, min(selectedRange.length, NSMaxRange(range) - p))
            tab.selection = TextSelection(anchor: p, head: end)
        }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        if tab.selections.count > 1 && marked == nil && replacementRange.location == NSNotFound,
           let value = (string as? NSAttributedString)?.string ?? string as? String {
            insertEverywhere(value)
            return
        }
        let continuing = !tab.suggestions.isEmpty
        guard replace(string, at: replacementRange) != nil else { return }
        unmarkText()
        if let s = string as? String, s == "." || (continuing && s.count == 1 && s.first?.isWhitespace == false) {
            tab.suggest(automatic: true)
        }
    }

    @objc func copy(_ sender: Any?) {
        let ranges = tab.selections.map(\.range).filter { $0.length > 0 }.sorted { $0.location < $1.location }
        guard !ranges.isEmpty else { return }
        let value = ranges.map { buffer.text($0) }.joined(separator: tab.doc.newline)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        guard tab.selections.contains(where: { $0.range.length > 0 }) else { return }
        copy(sender)
        insertEverywhere("")
    }

    @objc func paste(_ sender: Any?) {
        if let text = NSPasteboard.general.string(forType: .string) { pasteAtSelections(text) }
    }

    @objc func undo(_ sender: Any?) { unmarkText(); tab.doc.undo.undo() }
    @objc func redo(_ sender: Any?) { unmarkText(); tab.doc.undo.redo() }

    func step(from position: Int, forward: Bool, word: Bool = false) -> Int {
        let line = buffer.line(position), start = buffer.start(line), col = position - start
        let length = buffer.end(line) - start
        if forward && col >= length { return buffer.start(line + 1) }
        if !forward && col > length { return start + length }
        if !forward && col == 0 { return line == 0 ? 0 : buffer.end(line - 1) }
        if word { return wordStep(from: position, forward: forward) }
        if isWindowed(line) { return position + (forward ? 1 : -1) }
        let range = TextLayout.graphemeRange(at: forward ? col : col - 1, in: buffer.row(line))
        return start + (forward ? NSMaxRange(range) : range.location)
    }

    func horizontal(_ s: TextSelection, _ forward: Bool, _ flags: NSEvent.ModifierFlags) -> Int {
        if flags.contains(.command) {
            let row = buffer.line(s.head)
            return forward ? buffer.end(row) : buffer.start(row)
        }
        if !flags.contains(.shift), s.range.length > 0 {
            return forward ? NSMaxRange(s.range) : s.range.location
        }
        return step(from: s.head, forward: forward, word: flags.contains(.option))
    }

    func vertical(_ s: TextSelection, _ delta: Int, _ flags: NSEvent.ModifierFlags) -> Int {
        if flags.contains(.command) { return delta < 0 ? 0 : buffer.length }
        let current = buffer.line(s.head)
        let visual = tab.folds.visual(current) + delta
        if visual < 0 { return 0 }
        if visual >= visibleLineCount { return buffer.length }
        let row = tab.folds.logical(visual)
        let x = preferredX ?? horizontalPosition(current, s.head - buffer.start(current))
        if tab.selections.count == 1 { preferredX = x }
        return buffer.start(row) + columnAt(line: row, x: x)
    }

    func handleKey(_ event: NSEvent) {
        let flags = event.modifierFlags
        if marked != nil { interpretKeyEvents([event]); return }
        if !tab.suggestions.isEmpty {
            switch event.keyCode {
            case 125: tab.highlighted = min(tab.suggestions.count - 1, tab.highlighted + 1); return
            case 126: tab.highlighted = max(0, tab.highlighted - 1); return
            case 36, 48, 76: tab.acceptSuggestion(tab.highlighted); return
            case 53: tab.dismissSuggestions(); return
            default: break
            }
        }
        tab.editorNotice = nil
        if vimEnabled && motion(event) { return }
        let extend = flags.contains(.shift)
        if ![125, 126, 116, 121].contains(event.keyCode) { preferredX = nil }
        let page = max(1, Int(bounds.height / lineHeight) - 2)
        switch event.keyCode {
        case 49 where flags.contains(.control): tab.suggest(); return
        case 53:
            if tab.selections.count > 1 { tab.selections = [tab.selection] }
            else if let session = tab.find { session.close(tab) }
            else { tab.setCursor(tab.selection.head) }
        case 51, 117:
            deleteSelections(forward: event.keyCode == 117, flags: flags)
        case 36, 76: insertIndentedLine()
        case 48:
            if extend || tab.selections.contains(where: { $0.range.length > 0 }) {
                indentLines(outdent: extend)
            } else {
                let spaces = tab.selections.map { s in
                    let col = s.head - buffer.start(buffer.line(s.head))
                    return String(repeating: " ", count: indent - col % indent)
                }
                insertAtSelections(spaces)
            }
        case 123, 124, 125, 126, 116, 121, 115, 119:
            tab.dismissSuggestions()
            if tab.selections.count > 1 { preferredX = nil }
            tab.selections = tab.selections.map { s in
                let to: Int
                switch event.keyCode {
                case 123, 124: to = horizontal(s, event.keyCode == 124, flags)
                case 125, 126: to = vertical(s, event.keyCode == 125 ? 1 : -1, flags)
                case 116, 121: to = vertical(s, event.keyCode == 116 ? -page : page, flags)
                case 115: to = 0
                default: to = buffer.length
                }
                return TextSelection(anchor: extend ? s.anchor : to, head: to)
            }
            tab.revealRequest &+= 1
        default: interpretKeyEvents([event])
        }
        needsDisplay = true
    }
}
