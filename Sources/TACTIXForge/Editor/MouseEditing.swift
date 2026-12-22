import AppKit

extension CodeView {
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        tab.dismissSuggestions()
        unmarkText()
        preferredX = nil
        draggingBase = []
        columnOrigin = nil
        let p = convert(event.locationInWindow, from: nil)
        let offset = position(at: p), line = buffer.line(offset)
        if p.x < renderer.gutterWidth, p.x >= renderer.gutterWidth - 12,
           tab.folds.collapsed(line) || tab.doc.currentOutline.blocks[line] != nil {
            tab.toggleFold(at: line)
            return
        }
        let flags = event.modifierFlags
        if flags.contains(.option) && flags.contains(.shift) {
            columnOrigin = CGPoint(x: p.x + origin.x, y: p.y + origin.y)
        } else if flags.contains(.option) {
            if let index = tab.selections.firstIndex(where: { $0.head == offset }), tab.selections.count > 1 {
                tab.selections.remove(at: index)
                return
            }
            draggingBase = tab.selections
        }
        let active: TextSelection
        if event.clickCount >= 3 || p.x < renderer.gutterWidth {
            active = TextSelection(anchor: buffer.start(line), head: buffer.start(line + 1))
        } else if event.clickCount == 2, let range = word(at: offset) {
            active = TextSelection(range)
        } else {
            active = TextSelection(anchor: flags.contains(.shift) && columnOrigin == nil ? tab.selection.anchor : offset,
                                   head: offset)
        }
        tab.selections = [active] + draggingBase
        draggingAnchor = active.anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y < 0 || p.y > bounds.height {
            scroll(x: origin.x, y: origin.y + (p.y < 0 ? p.y : p.y - bounds.height))
        }
        if let columnOrigin {
            rectangle(from: CGPoint(x: columnOrigin.x - origin.x, y: columnOrigin.y - origin.y), to: p)
        } else {
            tab.selections = [TextSelection(anchor: draggingAnchor, head: position(at: p))] + draggingBase
        }
        needsDisplay = true
    }

    func rectangle(from start: CGPoint, to end: CGPoint) {
        let a = tab.folds.visual(lineAt(y: start.y)), b = tab.folds.visual(lineAt(y: end.y))
        let range = stride(from: b, through: a, by: b >= a ? -1 : 1)
        guard abs(b - a) < FindSession.limit else { tab.editorNotice = "Selection exceeds 4096 lines"; return }
        tab.selections = range.map { visual in
            let line = tab.folds.logical(visual), base = buffer.start(line)
            @MainActor func at(_ x: CGFloat) -> Int { base + columnAt(line: line, x: x + origin.x - renderer.textOriginX) }
            return TextSelection(anchor: at(start.x), head: at(end.x))
        }
    }
}
