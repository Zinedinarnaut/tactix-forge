import AppKit

enum MotionMode: String { case normal = "Normal", insert = "Insert", visual = "Visual" }

extension CodeView {
    /// A small modal navigation set. System shortcuts continue through AppKit.
    func motion(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            tab.mode = .normal
            tab.setCursor(tab.selection.head)
            motionPrefix = nil
            return true
        }
        guard tab.mode != .insert, event.modifierFlags.intersection([.command,.control,.option]).isEmpty,
              let key = event.characters, !key.isEmpty else { return false }
        if [123,124,125,126].contains(event.keyCode) { return false }
        let prefix = motionPrefix
        motionPrefix = nil
        let pos = tab.selection.head, visual = tab.mode == .visual
        let line = tab.line
        if prefix == "d" && key == "d" || prefix == "y" && key == "y" {
            let first = buffer.start(line), next = buffer.start(line + 1)
            tab.selection = TextSelection(anchor: first, head: next)
            copy(nil)
            if key == "d" { insertEverywhere("") } else { tab.setCursor(pos) }
            tab.mode = .normal
            return true
        }
        let destination: Int
        switch key {
        case "i", "I", "a", "A":
            tab.mode = .insert
            if key == "I" { tab.setCursor(buffer.start(line)) }
            else if key == "A" { tab.setCursor(buffer.end(line)) }
            else if key == "a" { tab.setCursor(min(buffer.end(line), step(from: pos, forward: true))) }
            else { tab.setCursor(pos) }
            return true
        case "v": tab.mode = visual ? .normal : .visual; tab.setCursor(pos); return true
        case "h": destination = max(buffer.start(line), step(from: pos, forward: false))
        case "l": destination = min(buffer.end(line), step(from: pos, forward: true))
        case "j", "k": destination = vertical(tab.selection, key == "j" ? 1 : -1, [])
        case "w", "b": destination = wordStep(from: pos, forward: key == "w", modal: true)
        case "0": destination = buffer.start(line)
        case "$": destination = buffer.end(line)
        case "g" where prefix == "g": destination = 0
        case "G": destination = buffer.start(buffer.count - 1)
        case "d", "y":
            if visual {
                if key == "d" { cut(nil) } else { copy(nil); tab.setCursor(pos) }
                tab.mode = .normal
            } else { motionPrefix = key }
            return true
        case "g": motionPrefix = key; return true
        case "x": deleteSelections(forward: true); return true
        case "u": undo(nil); return true
        case "p": paste(nil); return true
        case "%": tab.jumpToBracket(); return true
        default: return true
        }
        if !["j","k"].contains(key) { preferredX = nil }
        tab.setCursor(destination, extending: visual)
        return true
    }
}

extension EditorTab {
    func jumpToBracket() {
        let pair = doc.buffer.bracketPair(at: selection.head)
        guard pair.count == 2 else { editorNotice = "No matching bracket"; return }
        let atClose = selection.head == pair[1] || selection.head == pair[1]+1
        setCursor(atClose ? pair[0] : pair[1])
        focus()
    }
}
