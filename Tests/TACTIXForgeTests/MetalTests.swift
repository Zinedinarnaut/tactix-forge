import AppKit
import Metal
import QuartzCore
import XCTest
@testable import TACTIXForge

final class MetalTests: XCTestCase {
    @MainActor
    func testHitTestingUsesUTF16GraphemeBoundaries() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        for line in ["", "café", "cafe\u{301}", "a\t👩🏾‍🔧🇦🇺中 e\u{301}z"] {
            let stops = Set(line.indices.map { $0.utf16Offset(in: line) } + [line.utf16.count])
            for column in stops {
                let x = renderer.xOffset(in: line, column: column)
                XCTAssertEqual(renderer.column(in: line, xOffset: x), column)
            }
            let end = renderer.xOffset(in: line, column: line.utf16.count)
            for x in stride(from: CGFloat(-10), through: end + 10, by: 0.5) {
                XCTAssertTrue(stops.contains(renderer.column(in: line, xOffset: x)))
            }
        }
    }

    @MainActor
    func testLayoutRespondsToSettingsAndGutterChanges() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let initialWidth = renderer.gutterWidth
        renderer.setLineCount(10_000)
        XCTAssertGreaterThan(renderer.gutterWidth, initialWidth)
        XCTAssertGreaterThan(renderer.textOriginX, renderer.gutterWidth)
        for width in [4, 2, 8] {
            renderer.configure(fontSize: 14, dark: true, tabWidth: width)
            let x = renderer.xOffset(in: "a\tb", column: 2)
            XCTAssertEqual(x, renderer.cellWidth * CGFloat(width), accuracy: 0.01)
            XCTAssertEqual(renderer.column(in: "a\tb", xOffset: x), 2)
        }
    }

    @MainActor
    private func render(_ rows: [RenderRow], using renderer: MetalRenderer, size: CGSize,
                        scale: Int = 2, scrollX: CGFloat = 0) async throws -> [SIMD4<UInt8>] {
        let device = try XCTUnwrap(renderer.layer.device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let width = Int(size.width) * scale, height = Int(size.height) * scale
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        renderer.prepare(rows: rows, top: 0, scrollX: scrollX, size: size, scale: CGFloat(scale))
        renderer.encode(into: texture, buffer: buffer)
        buffer.commit()
        await buffer.completed()
        XCTAssertEqual(buffer.status, .completed, buffer.error?.localizedDescription ?? "")
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: width * height)
        texture.getBytes(&pixels, bytesPerRow: width * 4,
                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels
    }

    @MainActor
    func testMetalDrawsHighlightedGlyphsOffscreen() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let span = RenderSpan(range: NSRange(location: 0, length: 3), kind: 1)
        let row = RenderRow(number: 1, text: "let", spans: [span])
        let size = CGSize(width: 180, height: 60)
        for scale in [1, 2] {
            var counts = [Int]()
            for font in [14, 28, 14] {
                renderer.configure(fontSize: CGFloat(font), dark: false)
                let pixels = try await render([row], using: renderer, size: size, scale: scale)
                let width = Int(size.width) * scale
                let tinted = pixels.indices.filter { Int(pixels[$0].z) - Int(pixels[$0].y) > 60 }
                XCTAssertGreaterThan(tinted.count, 10)
                XCTAssertTrue(tinted.allSatisfy { $0 % width >= Int(renderer.textOriginX) * scale })
                counts.append(tinted.count)
            }
            XCTAssertGreaterThan(counts[1], counts[0] * 2)
            XCTAssertEqual(counts[0], counts[2])
        }
    }

    @MainActor
    func testScrolledPaneCanShrinkBelowGutterWidth() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        renderer.setLineCount(100_000_000)
        let row = RenderRow(number: 1, text: String(repeating: "A", count: 500))
        let pixels = try await render([row], using: renderer, size: CGSize(width: 8, height: 30), scrollX: 500)
        XCTAssertTrue(pixels.allSatisfy { $0 == SIMD4(repeating: 255) })
    }

    @MainActor
    func testStackedMarksStayInsideTheirRow() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let rows = [RenderRow(number: 1, text: ""),
                    RenderRow(number: 2, text: "a" + String(repeating: "\u{302}", count: 12))]
        let pixels = try await render(rows, using: renderer, size: CGSize(width: 120, height: 60))
        let textStart = Int(renderer.textOriginX * 2)
        let rowHeight = Int(renderer.lineHeight * 2)
        let ink = pixels.indices.filter { $0 % 240 >= textStart && pixels[$0].x < 220 }
        XCTAssertFalse(ink.isEmpty)
        XCTAssertTrue(ink.allSatisfy { (rowHeight..<(rowHeight * 2)).contains($0 / 240) })
    }

    @MainActor
    func testCachedMultilingualFrameMatchesFirstRender() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        renderer.configure(fontSize: 42, dark: false)
        // Unique CJK glyphs span multiple pages, interleaved with recurring
        // line numbers. Cached frames can switch pages in a different order.
        let rows = (0..<14).map { number -> RenderRow in
            let start = 0x4e00 + number * 20
            let scalars = (start..<start + 20).compactMap(Unicode.Scalar.init)
            return RenderRow(number: number + 1, text: String(String.UnicodeScalarView(scalars)))
        }
        let size = CGSize(width: 1010, height: renderer.lineHeight * CGFloat(rows.count))
        let first = try await render(rows, using: renderer, size: size)
        let second = try await render(rows, using: renderer, size: size)
        XCTAssertTrue(first.elementsEqual(second))
        XCTAssertGreaterThan(second.lazy.filter { $0.x < 200 }.count, 100_000)
    }

    @MainActor
    func testAtlasRetainsRecentPagesAndEvictsOldOnes() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let atlas = try XCTUnwrap(GlyphAtlas(device: device, scale: 2))
        let font = NSFont.monospacedSystemFont(ofSize: 380, weight: .regular) as CTFont
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: letters.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count))
        let firstPage = atlas.texture
        var page = firstPage
        var pageCount = 1
        for glyph in glyphs {
            let (_, texture) = try XCTUnwrap(atlas.lookup(glyph, in: font))
            if page !== texture {
                page = texture
                pageCount += 1
                let (_, hit) = try XCTUnwrap(atlas.lookup(glyphs[0], in: font))
                if pageCount > 4 {
                    XCTAssertFalse(hit === firstPage)
                    return
                }
                XCTAssertTrue(hit === firstPage)
            }
        }
        XCTFail("Expected large glyphs to fill more than four atlas pages")
    }
}
