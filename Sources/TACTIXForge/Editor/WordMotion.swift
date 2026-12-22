import Foundation

/// Classify whole graphemes. Supplementary letters and decomposed accents
/// must stay together for word selection, Option-arrow and modal navigation.
private enum WordClass {
    case identifier, space, punctuation
    init(_ character: Character) {
        if character == "_" || character.isLetter || character.isNumber { self = .identifier }
        else if character.isWhitespace { self = .space }
        else { self = .punctuation }
    }
}

extension CodeView {
    func word(at position: Int) -> NSRange? {
        let line = buffer.line(position), start = buffer.start(line)
        let text = buffer.row(line)
        guard !text.isEmpty else { return nil }
        let column = min(position - start, text.utf16.count - 1)
        let cluster = TextLayout.graphemeRange(at: column, in: text)
        var left = String.Index(utf16Offset: cluster.location, in: text)
        if WordClass(text[left]) != .identifier {
            guard left > text.startIndex, WordClass(text[text.index(before: left)]) == .identifier else {
                return NSRange(location: start + cluster.location, length: cluster.length)
            }
            text.formIndex(before: &left)
        }
        var right = text.index(after: left)
        while left > text.startIndex && WordClass(text[text.index(before: left)]) == .identifier {
            text.formIndex(before: &left)
        }
        while right < text.endIndex && WordClass(text[right]) == .identifier {
            text.formIndex(after: &right)
        }
        let region = NSRange(left..<right, in: text)
        return NSRange(location: start + region.location, length: region.length)
    }

    func wordStep(from position: Int, forward: Bool, modal: Bool = false) -> Int {
        var line = buffer.line(position), offset = position
        while true {
            let text = buffer.row(line), start = buffer.start(line)
            let column = min(text.utf16.count, max(0, offset - start))
            let boundary = TextLayout.graphemeRange(at: column, in: text).location
            var cursor = String.Index(utf16Offset: boundary, in: text)
            func next() -> WordClass? {
                if forward {
                    return cursor < text.endIndex ? WordClass(text[cursor]) : nil
                }
                return cursor > text.startIndex ? WordClass(text[text.index(before: cursor)]) : nil
            }
            func skip(_ include: (WordClass) -> Bool) {
                while let kind = next(), include(kind) {
                    if forward { text.formIndex(after: &cursor) }
                    else { text.formIndex(before: &cursor) }
                }
            }
            if !modal {
                skip { $0 != .identifier }
                skip { $0 == .identifier }
                return start + cursor.utf16Offset(in: text)
            }
            if forward {
                if offset == position, let kind = next() { skip { $0 == kind } }
                skip { $0 == .space }
                if cursor < text.endIndex || line + 1 >= buffer.count || (offset != position && text.isEmpty) {
                    return start + cursor.utf16Offset(in: text)
                }
                line += 1
                offset = buffer.start(line)
            } else {
                skip { $0 == .space }
                if let kind = next() {
                    skip { $0 == kind }
                    return start + cursor.utf16Offset(in: text)
                }
                if line == 0 || (offset != position && text.isEmpty) { return start }
                line -= 1
                offset = buffer.end(line)
            }
        }
    }
}
