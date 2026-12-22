import Foundation
import TACTIXForgeEngine

struct TextSelection: Equatable, Sendable {
    var anchor = 0
    var head = 0
    var range: NSRange { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
    init(anchor: Int = 0, head: Int = 0) { self.anchor = anchor; self.head = head }
    init(_ range: NSRange) { self.init(anchor: range.location, head: NSMaxRange(range)) }
    static func caret(_ at: Int) -> Self { Self(anchor: at, head: at) }

    /// The first selection drives focus and native input. Secondary ranges
    /// stay in document order. Adjacent nonempty matches are independent.
    static func normalized(_ selections: [Self]) -> [Self] {
        guard selections.count > 1 else { return selections.isEmpty ? [Self()] : selections }
        let sorted = selections.enumerated().sorted {
            let a = $0.element.range, b = $1.element.range
            return (a.location, a.length) < (b.location, b.length)
        }
        var groups = [Self](), primary = 0
        for (index, item) in sorted {
            let b = item.range
            if let previous = groups.last, NSMaxRange(previous.range) > b.location
                || (NSMaxRange(previous.range) == b.location && (previous.range.length == 0 || b.length == 0)) {
                let bounds = NSUnionRange(previous.range, b)
                let direction = index == 0 ? item : previous
                groups[groups.count - 1] = direction.head >= direction.anchor ? Self(bounds)
                    : Self(anchor: NSMaxRange(bounds), head: bounds.location)
            } else { groups.append(item) }
            if index == 0 { primary = groups.count - 1 }
        }
        if primary != 0 { groups.insert(groups.remove(at: primary), at: 0) }
        return groups
    }
}

/// Before/after positions for a single transaction. Binary search keeps
/// thousands of cursors in a second pane from causing quadratic work.
struct EditPositions {
    var edits = [BufferEdit]()
    var inverse = [BufferEdit]()
    var delta = 0

    mutating func append(_ edit: BufferEdit, previous: String) {
        let changed = NSRange(location: edit.range.location + delta, length: edit.text.utf16.count)
        delta += changed.length - edit.range.length
        edits.append(edit)
        inverse.append(BufferEdit(range: changed, text: previous))
    }

    func transform(_ original: Int) -> Int {
        var low = 0, high = edits.count
        while low < high {
            let mid = (low + high) / 2
            if edits[mid].range.location <= original { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return original }
        let index = low - 1
        return NSMaxRange(inverse[index].range) + max(0, original - NSMaxRange(edits[index].range))
    }

    func transform(_ selection: TextSelection) -> TextSelection {
        TextSelection(anchor: transform(selection.anchor), head: transform(selection.head))
    }
}
