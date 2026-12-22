import AppKit
import TACTIXForgeEngine

struct ViewportCache {
    var rows = [Int: RenderRow]()
    var revision: UInt64 = 0
    var parsed: UInt64 = 0
    var fixed = [Int: Bool]()
    var bracketOffset = -1
    var brackets = [Int]()
}

extension CodeView {
    var visibleLineCount: Int { max(1, buffer.count - tab.folds.count) }

    func scrollToLine(_ line: Int) {
        let target = max(0, min(buffer.count - 1, line))
        scroll(x: origin.x, y: CGFloat(tab.folds.visual(target)) * lineHeight)
    }

    func lineAt(y: CGFloat) -> Int {
        let visual = Int(floor((y - inset + origin.y) / lineHeight))
        return tab.folds.logical(max(0, min(visibleLineCount - 1, visual)))
    }

    private func synchronizeCache() {
        if rowCache.revision != buffer.revision {
            rowCache = ViewportCache(revision: buffer.revision)
        }
        if rowCache.parsed != buffer.parsed {
            rowCache.parsed = buffer.parsed
            rowCache.rows.removeAll(keepingCapacity: true)
            rowCache.bracketOffset = -1
        }
    }

    /// A short Core Text window is exact on a monospaced ASCII line with
    /// no tabs. Keep the full shaping context for other scripts and runs.
    func isWindowed(_ line: Int) -> Bool {
        guard buffer.start(line + 1) - buffer.start(line) > 4096 else { return false }
        synchronizeCache()
        if let value = rowCache.fixed[line] { return value }
        if rowCache.fixed.count >= 256 { rowCache.fixed.removeAll(keepingCapacity: true) }
        let value = buffer.fixedWidthASCII(line)
        rowCache.fixed[line] = value
        return value
    }

    func horizontalPosition(_ line: Int, _ column: Int) -> CGFloat {
        if isWindowed(line) { return CGFloat(column) * renderer.cellWidth }
        return renderer.xOffset(in: buffer.row(line), column: column)
    }

    func columnAt(line: Int, x: CGFloat) -> Int {
        if isWindowed(line) {
            return min(buffer.end(line) - buffer.start(line), max(0, Int((x / renderer.cellWidth).rounded())))
        }
        return renderer.column(in: buffer.row(line), xOffset: x)
    }

    private func baseRow(_ line: Int, _ start: Int) -> RenderRow {
        let windowed = isWindowed(line)
        let width = Int(ceil(bounds.width / renderer.cellWidth)) + 160
        let base = windowed ? max(0, Int(origin.x / renderer.cellWidth) / 64 * 64 - 32) : 0
        if let hit = rowCache.rows[line], hit.columnBase == base,
           !windowed || hit.text.utf16.count >= width || base + hit.text.utf16.count >= (hit.logicalColumns ?? 0) {
            return hit
        }
        let count = buffer.end(line) - start
        let column = min(base, count)
        let end = windowed ? min(count, column + width) : count
        let value = buffer.text(NSRange(location: start + column, length: end - column))
        var row = RenderRow(number: line + 1, text: value)
        row.columnBase = column
        if windowed { row.logicalColumns = count }
        for span in buffer.highlights(start + column, start + end) {
            let lower = max(span.start, start + column), upper = min(span.end, start + end)
            if lower < upper {
                row.spans.append(RenderSpan(range: NSRange(location: lower - start - column, length: upper - lower),
                                            kind: Int(span.kind)))
            }
        }
        rowCache.rows[line] = row
        return row
    }

    func renderRows(y: CGFloat, focused: Bool, blink: Bool) -> (rows: [RenderRow], top: CGFloat) {
        synchronizeCache()
        if rowCache.parsed != rowCache.revision { waitForParse() }
        let first = max(0, Int(floor((y - inset) / lineHeight)))
        let end = min(visibleLineCount, first + Int(ceil(bounds.height / lineHeight)) + 2)
        if rowCache.rows.count > max(12, (end - first) * 3) { rowCache.rows.removeAll(keepingCapacity: true) }
        let current = tab.line, selections = tab.selections
        let folds = tab.folds, blocks = tab.doc.currentOutline.blocks
        let topLine = folds.logical(first)
        let extent = max(1, Int(bounds.height / lineHeight))
        if tab.visibleLineCount != extent { tab.visibleLineCount = extent }
        if tab.firstVisibleLine != topLine { tab.firstVisibleLine = topLine }
        if rowCache.bracketOffset != tab.selection.head {
            rowCache.bracketOffset = tab.selection.head
            rowCache.brackets = buffer.bracketPair(at: tab.selection.head)
        }
        let extras = selections.dropFirst()
        let matches = tab.find?.results ?? []
        var match = 0
        var secondary = extras.startIndex
        var rows = [RenderRow]()
        for visual in first..<max(first, end) {
            let line = folds.logical(visual)
            let start = buffer.start(line)
            var row = baseRow(line, start)
            let count = row.text.utf16.count, left = start + row.columnBase, right = left + count
            if let logical = row.logicalColumns { includeWidth(CGFloat(logical) * renderer.cellWidth) }
            else { includeWidth(renderer.lineWidth(in: row.text)) }
            func clipped(_ r: NSRange) -> NSRange? {
                guard r.length > 0, r.location <= right, NSMaxRange(r) > left else { return nil }
                let a = max(left, r.location), b = min(right + 1, NSMaxRange(r))
                return NSRange(location: a - left, length: b - a)
            }
            row.selection = clipped(selections[0].range)
            while match < matches.count && NSMaxRange(matches[match]) <= left { match += 1 }
            for result in matches[match...] {
                if result.location > right { break }
                if let range = clipped(result) { row.matches.append(range) }
            }
            row.current = line == current && focused
            if row.current && blink && (left...right).contains(selections[0].head) {
                row.caret = selections[0].head - left
            }
            while secondary < extras.endIndex && NSMaxRange(extras[secondary].range) < left { secondary += 1 }
            for other in extras[secondary...] {
                if other.range.location > right { break }
                if let selected = clipped(other.range) { row.extraSelections.append(selected) }
                if blink && focused && (left...right).contains(other.head) { row.extraCarets.append(other.head - left) }
            }
            if selections.count == 1 && selections[0].range.length == 0 {
                for position in rowCache.brackets where (left..<right).contains(position) {
                    row.brackets.append(.init(location: position - left, length: 1))
                }
            }
            row.foldable = blocks[line] != nil
            row.folded = folds.collapsed(line)
            for d in tab.doc.diagnostics where d.line <= line && d.endLine >= line {
                let from = line == d.line ? d.column - row.columnBase : 0
                let to = line == d.endLine ? d.endColumn - row.columnBase : count
                if from <= count && to >= 0 {
                    row.diagnostics.append(NSRange(location: max(0, from), length: max(1, min(count, to) - max(0, from))))
                }
            }
            rows.append(row)
        }
        return (rows, inset + CGFloat(first) * lineHeight - y)
    }
}
