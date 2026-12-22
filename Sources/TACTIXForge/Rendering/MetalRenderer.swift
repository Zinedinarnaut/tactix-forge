import AppKit
import Metal
import QuartzCore

struct RenderSpan {
    var range: NSRange
    var kind: Int
}

/// Number is one-based. All other coordinates are UTF-16 offsets into text,
/// excluding the line ending. A selection past EOL includes the newline.
struct RenderRow {
    var number: Int
    var text: String
    var spans: [RenderSpan] = []
    var selection: NSRange? = nil
    var diagnostics: [NSRange] = []
    var current: Bool = false
    var caret: Int? = nil
    var extraSelections: [NSRange] = []
    var extraCarets: [Int] = []
    var brackets: [NSRange] = []
    var matches: [NSRange] = []
    var folded = false
    var foldable = false
    // For windowed ASCII lines text and every range refer to the same slice.
    var columnBase = 0
    var logicalColumns: Int? = nil
}

/// One renderer per pane. Share the shader compilation and command queue,
/// but keep font metrics, layout and glyph caches local to the pane.
@MainActor
final class MetalRenderer {
    private static let sharedPipeline = EditorPipeline()
    private let pipeline: EditorPipeline
    let layer = CAMetalLayer()

    private var palette = EditorPalette(dark: false)
    private var fontSize: CGFloat = 0
    private var tabWidth = 0
    private var whitespace = false
    private var caretStyle = "bar"
    private var ligatures = false
    private var fontName = ""
    private var digits = 3
    private var baseline: CGFloat = 0
    private var numberBaseline: CGFloat = 0
    private var attributes = [NSAttributedString.Key: Any]()
    private var numberAttributes = [NSAttributedString.Key: Any]()
    private let layouts = NSCache<NSString, TextLayout>()
    private let numbers = NSCache<NSString, TextLayout>()
    private let windows = NSCache<NSString, TextLayout>()

    private var atlas: GlyphAtlas
    private var quads = [EditorQuad]()
    private var batches = [(texture: MTLTexture, start: Int)]()

    private(set) var lineHeight: CGFloat = 0
    private(set) var cellWidth: CGFloat = 0
    var gutterWidth: CGFloat { ceil(CGFloat(digits) * cellWidth) + 26 }
    var textOriginX: CGFloat { gutterWidth + 14 }
    var backgroundColor: NSColor { palette.backgroundColor }

    init?() {
        guard let pipeline = Self.sharedPipeline,
              let atlas = GlyphAtlas(device: pipeline.device, scale: 2) else { return nil }
        self.pipeline = pipeline
        self.atlas = atlas
        layer.device = pipeline.device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layouts.countLimit = 512
        layouts.totalCostLimit = 8 * 1024 * 1024
        numbers.countLimit = 256
        windows.countLimit = 32
        windows.totalCostLimit = 1024 * 1024
        configure(fontSize: 14, dark: false)
    }

    func configure(fontSize: CGFloat, dark: Bool, tabWidth: Int = 4, whitespace: Bool = false,
                   caretStyle: String = "bar", ligatures: Bool = false, fontName: String = "") {
        palette = EditorPalette(dark: dark)
        layer.backgroundColor = backgroundColor.cgColor
        self.whitespace = whitespace
        self.caretStyle = caretStyle
        guard self.fontSize != fontSize || self.tabWidth != tabWidth ||
              self.ligatures != ligatures || self.fontName != fontName else { return }
        self.ligatures = ligatures
        self.fontName = fontName
        self.fontSize = fontSize
        self.tabWidth = tabWidth

        let requested = fontName.isEmpty ? nil : NSFont(name: fontName, size: fontSize)
        let font = requested.flatMap { $0.isFixedPitch ? $0 : nil }
            ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let small = NSFont.monospacedDigitSystemFont(ofSize: max(9, fontSize * 0.84), weight: .regular)
        cellWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        lineHeight = ceil(font.ascender - font.descender + font.leading + max(4, fontSize * 0.38))
        baseline = (lineHeight + font.ascender + font.descender) / 2
        numberBaseline = (lineHeight + small.ascender + small.descender) / 2
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = .leftToRight
        paragraph.tabStops = []
        paragraph.defaultTabInterval = CGFloat(max(1, tabWidth)) * cellWidth
        attributes = [.font: font, .ligature: ligatures ? 2 : 0, .paragraphStyle: paragraph]
        numberAttributes = [.font: small]
        layouts.removeAllObjects()
        numbers.removeAllObjects()
        windows.removeAllObjects()
    }

    func setLineCount(_ count: Int) {
        digits = max(3, String(count).count)
    }

    private func layout(_ text: String, isNumber: Bool = false, windowed: Bool = false) -> TextLayout {
        let cache = windowed ? windows : isNumber ? numbers : layouts
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit }
        var style = isNumber ? numberAttributes : attributes
        if windowed {
            style[.ligature] = 0
            style[.kern] = 0
        }
        let result = TextLayout(key, attributes: style)
        cache.setObject(result, forKey: key, cost: 512 + key.length * 64)
        return result
    }

    func lineWidth(in text: String) -> CGFloat { layout(text).width }

    func xOffset(in text: String, column: Int) -> CGFloat {
        layout(text).x(for: column)
    }

    func column(in text: String, xOffset: CGFloat) -> Int {
        layout(text).column(at: xOffset)
    }

    func draw(rows: [RenderRow], top: CGFloat, scrollX: CGFloat, size: CGSize, scale: CGFloat) {
        let pixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard pixels.width > 0, pixels.height > 0 else { return }
        if layer.contentsScale != scale { layer.contentsScale = scale }
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        prepare(rows: rows, top: top, scrollX: scrollX, size: size, scale: scale)
        defer { batches.removeAll(keepingCapacity: true) }
        guard let drawable = layer.nextDrawable(),
              let buffer = pipeline.queue.makeCommandBuffer() else { return }
        encode(into: drawable.texture, buffer: buffer)
        buffer.present(drawable)
        buffer.commit()
    }

    /// Build the visible frame before acquiring a drawable. The same frame
    /// can be encoded to an offscreen texture without attaching an NSWindow.
    func prepare(rows: [RenderRow], top: CGFloat, scrollX: CGFloat, size: CGSize, scale: CGFloat) {
        // A single line can contain thousands of overlapping combining marks.
        // Keep reusable storage proportional to the visible grid after it leaves.
        let grid = ceil(size.width / cellWidth) * ceil(size.height / lineHeight)
        let capacity = max(1024, Int(grid) * 4)
        batches.removeAll(keepingCapacity: batches.capacity <= capacity)
        quads.removeAll(keepingCapacity: quads.capacity <= capacity)
        if atlas.scale != scale, let replacement = GlyphAtlas(device: pipeline.device, scale: scale) {
            atlas = replacement
        }
        batches.append((atlas.texture, 0))
        for (index, row) in rows.enumerated() {
            let y = top + CGFloat(index) * lineHeight
            guard y < size.height, y + lineHeight > 0 else { continue }
            let origin = textOriginX + CGFloat(row.columnBase) * cellWidth - scrollX
            let text = layout(row.text, windowed: row.logicalColumns != nil)
            if row.current { rect(0, y, size.width, lineHeight, palette.current) }
            let paint = RowDecorations(text: text, origin: origin, y: y, left: gutterWidth,
                                       right: size.width, height: lineHeight, cell: cellWidth,
                                       palette: palette, caretStyle: caretStyle, scale: scale)
            paint.backgrounds(for: row, in: &quads)
            append(text, x: origin, rowY: y, baseline: baseline, clipLeft: gutterWidth, clipRight: size.width,
                   color: palette.color(0), spans: row.spans, markers: whitespace ? paint : nil)
            paint.foreground(for: row, in: &quads)
            if row.folded {
                let width = row.logicalColumns.map { CGFloat($0 - row.columnBase) * cellWidth } ?? text.width
                append(layout("…"), x: origin + width + cellWidth, rowY: y, baseline: baseline,
                       clipLeft: gutterWidth, clipRight: size.width, color: palette.number)
            }

            let number = layout(String(row.number), isNumber: true)
            append(number, x: gutterWidth - 12 - number.width, rowY: y, baseline: numberBaseline,
                   clipLeft: 0, clipRight: gutterWidth, color: row.current ? palette.currentNumber : palette.number)
        }
        rect(gutterWidth - 1 / scale, 0, 1 / scale, size.height, palette.separator)
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: EditorColor) {
        quads.paint(x, y, width, height, scale: atlas.scale, color: color)
    }

    private func append(_ text: TextLayout, x: CGFloat, rowY: CGFloat, baseline: CGFloat,
                        clipLeft: CGFloat, clipRight: CGFloat,
                        color: EditorColor, spans: [RenderSpan] = [], markers: RowDecorations? = nil) {
        guard clipLeft < clipRight else { return }
        let scale = atlas.scale
        let minX = Int((clipLeft * scale).rounded()), maxX = Int((clipRight * scale).rounded())
        let minY = Int((rowY * scale).rounded()), maxY = Int(((rowY + lineHeight) * scale).rounded())
        let overscan = fontSize * 2
        for run in text.runs {
            run.forEachVisible(from: clipLeft - x - overscan, to: clipRight - x + overscan) { id, position, column in
                if let markers, column >= 0, column < text.length {
                    let c = text.source.character(at: column)
                    if c == 32 || c == 9 { markers.markSpace(tab: c == 9, x: x + position.x, in: &quads) }
                }
                guard let (glyph, texture) = atlas.lookup(id, in: run.font), glyph.width > 0 else { return }
                let origin = Int(((x + position.x) * scale).rounded()) + glyph.left
                let originY = Int(((rowY + baseline - position.y) * scale).rounded()) - glyph.top
                let left = max(origin, minX)
                let top = max(originY, minY)
                let width = min(maxX, origin + glyph.width) - left
                let height = min(maxY, originY + glyph.height) - top
                guard width > 0, height > 0 else { return }
                let frame = SIMD4<Float>(Float(left), Float(top), Float(width), Float(height))
                let texels = SIMD4<Float>(Float(glyph.x + left - origin), Float(glyph.y + top - originY),
                                          Float(width), Float(height))
                let tint: EditorColor
                if run.hasColor {
                    tint = SIMD4(repeating: 1)
                } else if let kind = spans.kind(at: column) {
                    tint = palette.color(kind)
                } else {
                    tint = color
                }
                if batches.last?.texture !== texture {
                    batches.append((texture, quads.count))
                }
                quads.append(EditorQuad(frame: frame, texels: texels, color: tint))
            }
        }
    }

    func encode(into texture: MTLTexture, buffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.loadAction = .clear
        color.storeAction = .store
        let clear = palette.background
        color.clearColor = MTLClearColorMake(Double(clear.x), Double(clear.y), Double(clear.z), 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline.state)
        var size = SIMD2<Float>(Float(texture.width), Float(texture.height))
        encoder.setVertexBytes(&size, length: MemoryLayout.size(ofValue: size), index: 1)
        guard !quads.isEmpty, let instances = quads.withUnsafeBytes({ bytes in
            pipeline.device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else { return }
        for index in batches.indices {
            let (texture, start) = batches[index]
            let end = index + 1 < batches.count ? batches[index + 1].start : quads.count
            guard end > start else { continue }
            encoder.setVertexBuffer(instances, offset: start * MemoryLayout<EditorQuad>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: end - start)
        }
    }
}

private extension Array where Element == RenderSpan {
    /// Core returns spans sorted by UTF-16 start. Lookup in logical order
    /// also handles runs whose glyphs are drawn right-to-left.
    func kind(at column: Int) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid].range.location <= column { low = mid + 1 } else { high = mid }
        }
        guard low > 0, self[low - 1].range.contains(column) else { return nil }
        return self[low - 1].kind
    }
}
