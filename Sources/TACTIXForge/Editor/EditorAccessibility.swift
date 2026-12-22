import AppKit

/// AppKit's text accessibility protocol and NSTextInputClient share the
/// same UTF-16 offsets. Do not maintain a second text storage for VoiceOver.
extension CodeView {
    override func accessibilityNumberOfCharacters() -> Int { buffer.length }
    override func accessibilityValue() -> Any? { buffer.text() }
    override func accessibilitySelectedText() -> String? { try? buffer.read(selectedRange()) }
    override func accessibilitySelectedTextRange() -> NSRange { selectedRange() }
    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        tab.selections.map { NSValue(range: $0.range) }
    }
    override func accessibilityInsertionPointLineNumber() -> Int { tab.line }

    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        setAccessibilitySelectedTextRanges([NSValue(range: range)])
    }

    override func setAccessibilitySelectedTextRanges(_ values: [NSValue]?) {
        guard let values, !values.isEmpty, values.count <= FindSession.limit else { return }
        let type = String(cString: NSValue(range: .init()).objCType)
        var selections = [TextSelection]()
        for value in values {
            guard String(cString: value.objCType) == type else { return }
            let range = value.rangeValue
            guard validTextRange(range), isCaretBoundary(range.location),
                  range.length == 0 || isCaretBoundary(NSMaxRange(range)) else { return }
            selections.append(TextSelection(range))
        }
        unmarkText()
        tab.dismissSuggestions()
        tab.selections = selections
        tab.revealRequest &+= 1
        needsDisplay = true
    }

    override func setAccessibilitySelectedText(_ value: String?) {
        if let value { insertText(value, replacementRange: selectedRange()) }
    }

    override func accessibilityString(for range: NSRange) -> String? { try? buffer.read(range) }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let value = try? buffer.read(range) else { return nil }
        return NSAttributedString(string: value)
    }

    override func accessibilityLine(for index: Int) -> Int {
        guard index >= 0, index <= buffer.length else { return NSNotFound }
        return buffer.line(index)
    }

    override func accessibilityRange(forLine line: Int) -> NSRange {
        guard line >= 0, line < buffer.count else { return NSRange(location: NSNotFound, length: 0) }
        let start = buffer.start(line)
        return NSRange(location: start, length: buffer.start(line + 1) - start)
    }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        let first = lineAt(y: 0)
        let last = min(buffer.count, lineAt(y: max(0, bounds.height.nextDown)) + 1)
        let start = buffer.start(first)
        return NSRange(location: start, length: buffer.start(last) - start)
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let window, validTextRange(range) else { return .zero }
        let a = point(at: range.location), b = point(at: NSMaxRange(range))
        let frame = NSRect(x: a.y == b.y ? min(a.x, b.x) : renderer.textOriginX - origin.x,
                           y: a.y, width: a.y == b.y ? max(1, abs(b.x - a.x)) : bounds.width - renderer.textOriginX,
                           height: b.y - a.y + lineHeight)
        return window.convertToScreen(convert(frame, to: nil))
    }

    private func isCaretBoundary(_ index: Int) -> Bool {
        let line = buffer.line(index)
        let column = index - buffer.start(line)
        if column == 0 { return true }
        let end = buffer.end(line)
        if index >= end { return index == end }
        if isWindowed(line) { return true }
        return TextLayout.graphemeRange(at: column, in: buffer.row(line)).location == column
    }

    private func validTextRange(_ range: NSRange) -> Bool {
        guard range.location >= 0, range.length >= 0, range.location <= buffer.length,
              range.length <= buffer.length - range.location else { return false }
        for index in [range.location, NSMaxRange(range)] {
            if (try? buffer.read(NSRange(location: index, length: 0))) == nil { return false }
        }
        return true
    }
}
