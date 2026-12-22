import Foundation

/// Layout in points, composited with the glyphs in the same Metal pass.
struct RowDecorations {
    let text: TextLayout
    let origin, y, left, right, height, cell: CGFloat
    let palette: EditorPalette
    let caretStyle: String
    let scale: CGFloat

    func backgrounds(for row: RenderRow, in quads: inout [EditorQuad]) {
        for range in row.matches {
            text.forEachInterval(in: range) { a, b in
                strip(a, b, top: y + 1, height: height - 2, color: palette.match, in: &quads)
            }
        }
        for range in row.brackets {
            text.forEachInterval(in: range) { a, b in
                strip(a, b, top: y + 1, height: height - 2, color: palette.bracket, in: &quads)
            }
        }
        if let primary = row.selection { selection(primary, in: &quads) }
        for range in row.extraSelections { selection(range, in: &quads) }
    }

    private func selection(_ range: NSRange, in quads: inout [EditorQuad]) {
        guard range.length > 0, range.location >= 0, range.location <= text.length else { return }
        text.forEachInterval(in: range) { a, b in
            strip(a, b, top: y, height: height, color: palette.selection, in: &quads)
        }
        if range.length > text.length - range.location {
            strip(text.width, right - origin, top: y, height: height, color: palette.selection, in: &quads)
        }
    }

    func foreground(for row: RenderRow, in quads: inout [EditorQuad]) {
        for range in row.diagnostics {
            guard range.location >= 0, range.location <= text.length else { continue }
            if range.location == text.length || range.length == 0 {
                let x = text.x(for: range.location)
                strip(x, x + cell, top: y + height - 3.5, height: 3,
                      color: palette.diagnostic, shape: .wave, in: &quads)
            } else {
                text.forEachInterval(in: range) { a, b in
                    strip(a, b, top: y + height - 3.5, height: 3,
                          color: palette.diagnostic, shape: .wave, in: &quads)
                }
            }
        }
        if let primary = row.caret { caret(primary, in: &quads) }
        for column in row.extraCarets { caret(column, in: &quads) }
        if row.foldable || row.folded {
            quads.paint(left - 11, y + height / 2 - 5, 10, 10, scale: scale,
                        color: row.folded ? palette.caret : palette.number, shape: row.folded ? .folded : .expanded)
        }
    }

    private func caret(_ column: Int, in quads: inout [EditorQuad]) {
        guard column >= 0, column <= text.length else { return }
        let x = text.x(for: column)
        if caretStyle == "bar" {
            strip(x, x + 1.5, top: y + 1, height: height - 2, color: palette.caret, in: &quads)
            return
        }
        // A block or underline follows the actual grapheme advance, including
        // wide glyphs, tabs, fallback fonts and right-to-left runs.
        var a = x, b = x + cell
        if column < text.length {
            let cluster = TextLayout.graphemeRange(at: column, in: text.string)
            text.forEachInterval(in: cluster) { start, end in
                if end > start { a = start; b = end }
            }
        }
        if caretStyle == "block" {
            strip(a, b, top: y + 1, height: height - 2, color: palette.caret * 0.38, in: &quads)
        } else {
            strip(a, b, top: y + height - 3, height: 2, color: palette.caret, in: &quads)
        }
    }

    /// Called only for visible glyphs. Tabs consume a variable number of
    /// cells, so anchor the arrow within the first cell.
    func markSpace(tab: Bool, x: CGFloat, in quads: inout [EditorQuad]) {
        let size = tab ? min(cell, 14) : min(cell, 4)
        let start = x + (cell - size) / 2
        guard start >= left, start < right else { return }
        quads.paint(start, y + (height - size) / 2, size, size, scale: scale,
                    color: palette.whitespace, shape: tab ? .tab : .space)
    }

    private func strip(_ start: CGFloat, _ end: CGFloat, top: CGFloat, height: CGFloat, color: EditorColor,
                       shape: EditorShape = .solid, in quads: inout [EditorQuad]) {
        let x = max(left, origin + start)
        quads.paint(x, top, min(right, origin + end) - x, height, scale: scale, color: color, shape: shape)
    }
}

extension Array where Element == EditorQuad {
    mutating func paint(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, scale: CGFloat,
                        color: EditorColor, shape: EditorShape = .solid) {
        guard width > 0, height > 0 else { return }
        let left = (x * scale).rounded(), top = (y * scale).rounded()
        let right = ((x + width) * scale).rounded(), bottom = ((y + height) * scale).rounded()
        guard left < right, top < bottom else { return }
        let frame = SIMD4<Float>(Float(left), Float(top), Float(right - left), Float(bottom - top))
        append(EditorQuad(frame: frame, texels: SIMD4(shape.rawValue, 0, 0, 1), color: color))
    }
}
