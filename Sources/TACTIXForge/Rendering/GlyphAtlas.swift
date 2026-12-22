import AppKit
import Metal

/// Pages are append-only. Retain up to four (16 MiB) so a viewport spanning
/// multiple pages can redraw without rasterizing every glyph again. In-flight
/// commands retain any evicted textures they still reference.
final class GlyphAtlas {
    private struct Key: Hashable {
        let font: CTFont
        let glyph: CGGlyph
    }

    struct Entry {
        let x: Int
        let y: Int
        let left: Int
        let top: Int
        let width: Int
        let height: Int

        static let blank = Entry(x: 0, y: 0, left: 0, top: 0, width: 0, height: 0)
    }

    private var entries = [Key: Entry]()
    private var previous = [(texture: MTLTexture, entries: [Key: Entry])]()
    private var x = 0, y = 0, shelfHeight = 0
    private(set) var texture: MTLTexture
    let scale: CGFloat

    init?(device: MTLDevice, scale: CGFloat) {
        guard let texture = Self.makePage(device) else { return nil }
        self.texture = texture
        self.scale = scale
    }

    private static func makePage(_ device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1024, height: 1024, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "Editor glyphs"
        return texture
    }

    func lookup(_ id: CGGlyph, in font: CTFont) -> (Entry, MTLTexture)? {
        let key = Key(font: font, glyph: id)
        if let hit = entries[key] { return (hit, texture) }
        for page in previous.reversed() {
            if let hit = page.entries[key] { return (hit, page.texture) }
        }

        var glyph = id
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
        guard !bounds.isEmpty, !bounds.isInfinite else {
            entries[key] = .blank
            return nil
        }
        let left = Int(floor(bounds.minX * scale)) - 1
        let top = Int(ceil(bounds.maxY * scale)) + 1
        let width = Int(ceil(bounds.maxX * scale)) - left + 1
        let height = top - Int(floor(bounds.minY * scale)) + 1
        guard width <= texture.width, height <= texture.height else { return nil }
        if x + width > texture.width {
            x = 0
            y += shelfHeight
            shelfHeight = 0
        }
        if y + height > texture.height {
            guard let page = Self.makePage(texture.device) else { return nil }
            if previous.count == 3 { previous.removeFirst() }
            previous.append((texture, entries))
            texture = page
            entries = [:]
            x = 0
            y = 0
            shelfHeight = 0
        }

        // Core Text supplies masks and full-colour emoji at native pixel
        // density. The Metal pass positions, colours and composites them.
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return nil }

        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setShouldSmoothFonts(false)
        context.setShouldAntialias(true)
        context.setFillColor(gray: 1, alpha: 1)
        context.translateBy(x: CGFloat(-left), y: CGFloat(height - top))
        context.scaleBy(x: scale, y: scale)
        var origin = CGPoint.zero
        CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
        texture.replace(
            region: MTLRegionMake2D(x, y, width, height), mipmapLevel: 0,
            withBytes: data, bytesPerRow: context.bytesPerRow
        )
        let entry = Entry(x: x, y: y, left: left, top: top, width: width, height: height)
        entries[key] = entry
        x += width
        shelfHeight = max(shelfHeight, height)
        return (entry, texture)
    }
}
