import AppKit
import CoreText

/// A shaped line can be reused when the parser finishes, the theme changes,
/// or another edit moves this text to a different row.
final class TextLayout {
    struct Run {
        private let run: CTRun
        let font: CTFont
        let hasColor: Bool

        init(_ run: CTRun) {
            self.run = run
            let attributes = CTRunGetAttributes(run) as NSDictionary
            font = attributes[kCTFontAttributeName] as! CTFont
            hasColor = CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs)
        }

        /// Borrow the shaped data only during traversal. Copying entire runs
        /// duplicates glyph data for long lines, even when only a few glyphs fit.
        /// Core Text can withhold any pointer, especially for fallback fonts.
        func forEachVisible(from left: CGFloat, to right: CGFloat,
                            _ visit: (CGGlyph, CGPoint, Int) -> Void) {
            guard left < right else { return }
            withExtendedLifetime(run) {
                let positions = CTRunGetPositionsPtr(run)
                let ids = CTRunGetGlyphsPtr(run)
                let columns = CTRunGetStringIndicesPtr(run)
                let count = CTRunGetGlyphCount(run)
                func position(_ index: Int) -> CGPoint {
                    if let positions { return positions[index] }
                    var point = CGPoint.zero
                    CTRunGetPositions(run, CFRange(location: index, length: 1), &point)
                    return point
                }
                func lowerBound(_ x: CGFloat) -> Int {
                    var low = 0, high = count
                    while low < high {
                        let mid = (low + high) / 2
                        if position(mid).x < x { low = mid + 1 } else { high = mid }
                    }
                    return low
                }
                let reordered = CTRunGetStatus(run).contains(.nonMonotonic)
                let range = reordered ? 0..<count : lowerBound(left)..<lowerBound(right)
                for i in range {
                    let point = position(i)
                    guard point.x >= left, point.x < right else { continue }
                    let one = CFRange(location: i, length: 1)
                    var glyph: CGGlyph = 0, column: CFIndex = 0
                    if let ids { glyph = ids[i] } else { CTRunGetGlyphs(run, one, &glyph) }
                    if let columns { column = columns[i] } else { CTRunGetStringIndices(run, one, &column) }
                    visit(glyph, point, column)
                }
            }
        }
    }

    private let line: CTLine
    private let bidi: BidirectionalLayout?
    let source: NSString
    let string: String
    let length: Int
    let width: CGFloat
    let runs: [Run]

    init(_ text: NSString, attributes: [NSAttributedString.Key: Any]) {
        source = text
        length = text.length
        string = text as String
        let attributed = NSAttributedString(string: string, attributes: attributes)
        line = CTLineCreateWithAttributedString(attributed)
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let shaped = CTLineGetGlyphRuns(line) as! [CTRun]
        bidi = BidirectionalLayout(shaped)
        runs = shaped.compactMap {
            CTRunGetGlyphCount($0) == 0 ? nil : Run($0)
        }
    }

    func x(for column: Int) -> CGFloat {
        let index = min(max(0, column), length)
        return bidi?.offset(for: index) ?? CTLineGetOffsetForStringIndex(line, index, nil)
    }

    /// UTF-16 coordinates can point inside a surrogate pair. Walk to the
    /// containing Swift Character, including joiners after combining marks.
    static func graphemeRange(at index: Int, in text: String) -> NSRange {
        let units = text.utf16
        guard index >= 0, index < units.count else {
            return NSRange(location: max(0, min(index, units.count)), length: 0)
        }
        var cursor = units.index(units.startIndex, offsetBy: index)
        var start = index
        while start > 0, String.Index(cursor, within: text) == nil {
            units.formIndex(before: &cursor)
            start -= 1
        }
        let end = text.index(after: cursor).utf16Offset(in: text)
        return NSRange(location: start, length: end - start)
    }

    func column(at x: CGFloat) -> Int {
        guard length > 0 else { return 0 }
        let point = CGPoint(x: min(width, max(0, x)), y: 0)
        let raw = CTLineGetStringIndexForPosition(line, point)
        let index = min(length, max(0, bidi?.resolve(raw, at: point.x) ?? raw))
        guard index > 0 && index < length else { return index }
        // Fonts can expose internal carets in a single grapheme cluster.
        let cluster = Self.graphemeRange(at: index, in: string)
        if index == cluster.location { return index }
        let start = self.x(for: cluster.location), end = self.x(for: cluster.upperBound)
        return abs(x - start) <= abs(x - end) ? cluster.location : cluster.upperBound
    }

    /// A logical selection can span multiple, non-adjacent visual intervals.
    /// Report each in its own run's direction. Caret affinity is immaterial.
    func forEachInterval(in range: NSRange, _ visit: (CGFloat, CGFloat) -> Void) {
        guard range.location >= 0, range.location < length, range.length > 0 else { return }
        let start = range.location, end = start + min(range.length, length - start)
        guard let bidi else { return visit(x(for: start), x(for: end)) }
        var low = 0, high = bidi.segments.count
        while low < high {
            let middle = (low + high) / 2
            if bidi.segments[middle].range.upperBound <= start { low = middle + 1 } else { high = middle }
        }
        for segment in bidi.segments.dropFirst(low) {
            guard segment.range.lowerBound < end else { break }
            let a = start <= segment.range.lowerBound ? segment.start : x(for: start)
            let b = end >= segment.range.upperBound ? segment.end : x(for: end)
            visit(min(a, b), max(a, b))
        }
    }
}
