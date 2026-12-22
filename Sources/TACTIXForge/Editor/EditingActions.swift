import AppKit
import TACTIXForgeEngine

extension CodeView {
    /// Inserts use one transaction and one undo registration. Preserve the
    /// active end separately from the sorted order sent across the ABI.
    @discardableResult
    func insertAtSelections(_ values: [String], backsteps: [Int] = []) -> Bool {
        let original = tab.selections
        guard original.count == values.count, backsteps.isEmpty || backsteps.count == original.count else { return false }
        let order = original.indices.sorted { original[$0].range.location < original[$1].range.location }
        let edits = order.map { BufferEdit(range: original[$0].range, text: values[$0]) }
        let ok = tab.doc.editBatch(edits, source: tab) { positions in
            original.indices.map { index in
                let base = positions.transform(original[index].range.location)
                return .caret(base - (backsteps.isEmpty ? 0 : backsteps[index]))
            }
        }
        if !ok { NSSound.beep() }
        preferredX = nil
        needsDisplay = true
        return ok
    }

    func insertEverywhere(_ text: String) {
        if tab.selections.count == 1 { insertText(text, replacementRange: selectedRange()) }
        else { insertAtSelections(Array(repeating: text, count: tab.selections.count)) }
    }

    func pasteAtSelections(_ text: String) {
        if tab.selections.count > 1 {
            let parts = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if parts.count == tab.selections.count {
                var values = [String](repeating: "", count: parts.count)
                let sorted = tab.selections.indices.sorted {
                    tab.selections[$0].range.location < tab.selections[$1].range.location
                }
                for (part, index) in zip(parts, sorted) { values[index] = String(part) }
                insertAtSelections(values)
                return
            }
        }
        insertEverywhere(text)
    }

    func insertIndentedLine() {
        var values = [String](), backsteps = [Int]()
        for selection in tab.selections {
            let pos = selection.range.location, start = buffer.start(buffer.line(pos))
            // Only the indentation and adjacent tokens matter on a long line.
            let prefix = buffer.text(.init(location: start, length: min(4096, pos - start)))
            let spaces = String(prefix.prefix { $0 == " " || $0 == "\t" })
            let before = pos > start ? buffer.text(.init(location: pos-1, length: 1)) : ""
            let end = NSMaxRange(selection.range)
            let next = end < buffer.length ? buffer.text(.init(location: end, length: 1)) : ""
            let close = ["{": "}", "(": ")", "[": "]"][before]
            let extra = close == nil ? "" : String(repeating: " ", count: indent)
            let tail = close == next ? tab.doc.newline + spaces : ""
            values.append(tab.doc.newline + spaces + extra + tail)
            backsteps.append(tail.utf16.count)
        }
        insertAtSelections(values, backsteps: backsteps)
    }

    private var selectedLines: [Int] {
        var lines = IndexSet()
        for item in tab.selections {
            let range = item.range
            let first = buffer.line(range.location)
            let last = buffer.line(range.length > 0 ? NSMaxRange(range) - 1 : range.location)
            lines.insert(integersIn: first...last)
            if lines.count > 16_384 { tab.editorNotice = "Select up to 16,384 lines"; return [] }
        }
        return Array(lines)
    }

    func indentLines(outdent: Bool) {
        let offsets = selectedLines.map { buffer.start($0) }
        let edits = offsets.compactMap { offset -> BufferEdit? in
            if !outdent {
                return BufferEdit(range: .init(location: offset, length: 0), text: String(repeating: " ", count: indent))
            }
            let limit = min(indent, buffer.length - offset)
            let value = (try? buffer.read(.init(location: offset, length: limit)))
                ?? buffer.text(.init(location: offset, length: max(0, limit - 1)))
            let length = value.first == "\t" ? 1 : value.prefix { $0 == " " }.count
            return length == 0 ? nil : BufferEdit(range: .init(location: offset, length: length), text: "")
        }
        tab.doc.editBatch(edits, source: tab)
    }

    func toggleComment() {
        let rows = selectedLines.compactMap { line -> (Int, String)? in
            let value = buffer.row(line)
            let count = value.prefix { $0 == " " || $0 == "\t" }.count
            let tail = value.dropFirst(count)
            guard !tail.isEmpty else { return nil }
            return (buffer.start(line) + count, String(tail.prefix(3)))
        }
        let remove = rows.allSatisfy { $0.1.hasPrefix("//") }
        let edits = rows.map { position, prefix in
            BufferEdit(range: NSRange(location: position, length: remove ? (prefix == "// " ? 3 : 2) : 0),
                       text: remove ? "" : "// ")
        }
        tab.doc.editBatch(edits, source: tab)
        tab.focus()
    }

    func deleteSelections(forward: Bool, flags: NSEvent.ModifierFlags = []) {
        let items = tab.selections.map { s in
            if s.range.length != 0 { return s }
            return TextSelection(anchor: s.head, head: horizontal(s, forward, flags))
        }
        let combined = TextSelection.normalized(items).sorted { $0.range.location < $1.range.location }
        let edits = combined.map { BufferEdit(range: $0.range, text: "") }
        let before = tab.selections
        tab.doc.editBatch(edits, source: tab) { positions in
            before.map { .caret(positions.transform($0.range.location)) }
        }
        preferredX = nil
    }

    func addCaret(_ delta: Int) {
        let s = tab.selection
        let row = tab.folds.visual(tab.line) + delta
        guard row >= 0, row < visibleLineCount, tab.selections.count < FindSession.limit else { return }
        let target = tab.folds.logical(row)
        let x = preferredX ?? horizontalPosition(tab.line, tab.column)
        preferredX = x
        let at = buffer.start(target) + columnAt(line: target, x: x)
        guard at != s.head else { return }
        tab.dismissSuggestions()
        tab.selections = [.caret(at)] + tab.selections
        tab.revealRequest &+= 1
        tab.focus()
        needsDisplay = true
    }
}
