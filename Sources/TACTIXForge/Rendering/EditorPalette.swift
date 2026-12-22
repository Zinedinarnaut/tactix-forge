import AppKit

typealias EditorColor = SIMD4<Float>

private func rgb(_ hex: Int) -> EditorColor {
    EditorColor(Float(hex >> 16), Float(hex >> 8 & 255), Float(hex & 255), 255) / 255
}

struct EditorPalette {
    let background: EditorColor
    let current: EditorColor
    let number: EditorColor
    let currentNumber: EditorColor
    let separator: EditorColor
    let selection: EditorColor
    let bracket: EditorColor
    let match: EditorColor
    let whitespace: EditorColor
    let caret: EditorColor
    let diagnostic: EditorColor
    private let syntax: [EditorColor]

    init(dark: Bool) {
        background = rgb(dark ? 0x1C1D20 : 0xFFFFFF)
        current = rgb(dark ? 0x26282D : 0xF4F6FA)
        number = rgb(dark ? 0x898D98 : 0x7B808C)
        currentNumber = rgb(dark ? 0xE0E2EB : 0x363A44)
        separator = rgb(dark ? 0x303238 : 0xE9EBF0)
        bracket = rgb(dark ? 0x3B5056 : 0xC5ECE7)
        match = rgb(dark ? 0x634D1F : 0xFFE89E)
        whitespace = rgb(dark ? 0x737B89 : 0x9BA3B1)
        selection = rgb(dark ? 0x29466B : 0xCDE4FF)
        caret = rgb(dark ? 0x67B3FF : 0x006FDE)
        diagnostic = rgb(dark ? 0xFF6961 : 0xD82B35)
        // Rust IdeSpan kinds, with default text at index 0.
        syntax = (dark ? [
            0xE6E7EB, 0xFF89BE, 0xFF9B87, 0x929CAE, 0xF3CD83, 0x79DCCF,
            0xA8C6FF, 0xD4ACFF, 0x90D3F4, 0xCFD1DD, 0xEDB486
        ] : [
            0x232631, 0xA7167A, 0xB62425, 0x647285, 0x915206, 0x006965,
            0x2357AB, 0x6D36A6, 0x0D607E, 0x484F60, 0x8D4824
        ]).map(rgb)
    }

    func color(_ kind: Int) -> EditorColor {
        syntax[syntax.indices.contains(kind) ? kind : 0]
    }

    var backgroundColor: NSColor {
        NSColor(srgbRed: CGFloat(background.x), green: CGFloat(background.y),
                blue: CGFloat(background.z), alpha: 1)
    }
}
