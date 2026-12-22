import CoreText
import Foundation

/// Core Text can return the same primary offset for two different logical
/// insertion points at a writing direction change. Resolve those pairs once
/// per mixed line, keeping storage proportional to runs rather than characters.
struct BidirectionalLayout {
    struct Segment {
        let range: Range<Int>
        let start, end: CGFloat
    }

    private struct Edge {
        let x: CGFloat
        let left, right: Int
        var column = -1
    }

    let segments: [Segment]
    private var edges: [Edge] = []
    private var positions: [Int: (primary: Int, alternate: Int)] = [:]

    init?(_ runs: [CTRun]) {
        guard runs.contains(where: { CTRunGetStatus($0).contains(.rightToLeft) }) else { return nil }
        var spans = [Segment]()
        var x: CGFloat = 0
        var previous: Int?
        for run in runs {
            let r = CTRunGetStringRange(run)
            guard r.location >= 0, r.length > 0 else { continue }
            let range = r.location..<(r.location + r.length)
            let rtl = CTRunGetStatus(run).contains(.rightToLeft)
            let next = x + CGFloat(CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil))
            spans.append(Segment(range: range, start: rtl ? next : x, end: rtl ? x : next))
            let first = rtl ? range.upperBound : range.lowerBound
            edges.append(Edge(x: x, left: previous ?? first, right: first))
            previous = rtl ? range.lowerBound : range.upperBound
            x = next
        }
        guard let previous else { return nil }
        edges.append(Edge(x: x, left: previous, right: previous))
        segments = spans.sorted { $0.range.lowerBound < $1.range.lowerBound }

        // Each logical boundary belongs to at most two visual edges. Start
        // with the forced choices at the ends, then resolve interior pairs.
        for (i, edge) in edges.enumerated() {
            positions[edge.left] = (i, positions[edge.left]?.primary ?? i)
            if edge.left != edge.right { positions[edge.right] = (i, positions[edge.right]?.primary ?? i) }
        }
        assign(start: 0)
        assign(start: edges.count - 1)
        for i in edges.indices where edges[i].column == -1 { assign(start: i) }
    }

    private mutating func assign(start: Int) {
        var i = start, column = edges[start].left
        while edges[i].column == -1, let pair = positions[column] {
            edges[i].column = column
            let other = pair.primary == i ? pair.alternate : pair.primary
            positions[column] = (i, other)
            i = other
            column = edges[i].left == column ? edges[i].right : edges[i].left
        }
    }

    func offset(for column: Int) -> CGFloat? {
        positions[column].map { edges[$0.primary].x }
    }

    func resolve(_ column: Int, at x: CGFloat) -> Int {
        guard let pair = positions[column] else { return column }
        let a = edges[pair.primary], b = edges[pair.alternate]
        return abs(x - a.x) <= abs(x - b.x) ? a.column : b.column
    }
}
