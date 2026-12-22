import AppKit
import Metal
import XCTest
@testable import TACTIXForge

final class Phase2MetalTests: XCTestCase {
    func testGraphemeRangeUsesSwiftCharacterBoundaries() {
        let source = "a\u{301}\u{200c}👩🏾‍🔧🇦🇺e\u{301}#️⃣"
        for first in source.indices {
            let range = NSRange(first..<source.index(after: first), in: source)
            for column in range.location..<range.upperBound {
                XCTAssertEqual(TextLayout.graphemeRange(at: column, in: source), range)
            }
        }
        XCTAssertEqual(TextLayout.graphemeRange(at: -1, in: source), NSRange(location: 0, length: 0))
        XCTAssertEqual(TextLayout.graphemeRange(at: Int.max, in: source),
                       NSRange(location: source.utf16.count, length: 0))
    }

    @MainActor
    func testHitTestingAtDirectionChangesAndGraphemeClusters() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        for text in ["ab אבג de", "אבג", "abc אבג", "אבג a", "مرحبا 42 hello",
                     "1 אבג 421", "a\tא\tב", "🇦🇺e\u{301} مرحبا בְּרֵאשִׁית x", "a👩🏾‍🔧中"] {
            let stops = Set(text.indices.map { $0.utf16Offset(in: text) } + [text.utf16.count])
            for column in stops {
                let x = renderer.xOffset(in: text, column: column)
                XCTAssertEqual(renderer.column(in: text, xOffset: x), column, text)
            }
            for x in stride(from: -1, through: renderer.lineWidth(in: text) + 1, by: 0.5) {
                XCTAssertTrue(stops.contains(renderer.column(in: text, xOffset: x)), text)
            }
        }
    }

    private struct Image {
        let pixels: [UInt32]
        let width: Int
        func at(_ x: CGFloat, _ y: CGFloat) -> UInt32 {
            pixels[Int(y * 2) * width + Int(x * 2)]
        }
        func ink(from left: CGFloat, to right: CGFloat) -> Int {
            let lower = Int((left * 2).rounded()), upper = Int((right * 2).rounded())
            return pixels.indices.lazy.filter { (lower..<upper).contains($0 % width) && pixels[$0] != .max }.count
        }
    }

    @MainActor
    private func render(_ row: RenderRow, with renderer: MetalRenderer, scroll: CGFloat = 0) async throws -> Image {
        let device = try XCTUnwrap(renderer.layer.device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let size = CGSize(width: 360, height: renderer.lineHeight)
        let w = Int(size.width) * 2, h = Int(size.height) * 2
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w,
                                                                  height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        renderer.prepare(rows: [row], top: 0, scrollX: scroll, size: size, scale: 2)
        renderer.encode(into: target, buffer: command)
        command.commit()
        await command.completed()
        XCTAssertEqual(command.status, .completed, command.error?.localizedDescription ?? "")
        var pixels = [UInt32](repeating: 0, count: w * h)
        target.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return Image(pixels: pixels, width: w)
    }

    @MainActor
    func testSelectionsAndBracketHighlightsAreIndependent() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let row = RenderRow(number: 1, text: "(      )", selection: NSRange(location: 1, length: 2),
                            extraSelections: [.init(location: 5, length: 2)],
                            brackets: [.init(location: 0, length: 1), .init(location: 7, length: 1)])
        let image = try await render(row, with: renderer)
        let colors = (0..<8).map { image.at(renderer.textOriginX + renderer.cellWidth * (CGFloat($0) + 0.5), 2) }
        XCTAssertEqual(colors[0], colors[7])
        XCTAssertEqual(colors[1], colors[5])
        XCTAssertEqual(colors[3], .max)
        XCTAssertEqual(Set(colors).count, 3)
    }

    @MainActor
    func testPartialBidirectionalSelectionLeavesVisualGap() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let row = RenderRow(number: 1, text: "ab אבג de", selection: .init(location: 1, length: 3))
        let image = try await render(row, with: renderer)
        let x = renderer.textOriginX, cell = renderer.cellWidth
        let selected = image.at(x + 1.5 * cell, 2)
        XCTAssertNotEqual(selected, .max)
        XCTAssertEqual(image.at(x + 3.5 * cell, 2), .max)
        XCTAssertEqual(image.at(x + 5.5 * cell, 2), selected)
        XCTAssertEqual(image.at(x + 6.5 * cell, 2), .max)
    }

    @MainActor
    func testMultipleCaretsHonorAllThreeShapes() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let row = RenderRow(number: 1, text: "   ", caret: 0, extraCarets: [3])
        var coverage = [Int]()
        for style in ["bar", "block", "underline"] {
            renderer.configure(fontSize: 14, dark: false, caretStyle: style)
            let image = try await render(row, with: renderer)
            let x = renderer.textOriginX, cell = renderer.cellWidth
            let count = image.ink(from: x, to: x + cell)
            XCTAssertGreaterThan(count, 0)
            XCTAssertGreaterThan(image.ink(from: x + 3 * cell, to: x + 4 * cell), 0)
            XCTAssertEqual(image.ink(from: x + cell, to: x + 3 * cell), 0)
            coverage.append(count)
        }
        XCTAssertGreaterThan(coverage[1], coverage[0])
        XCTAssertGreaterThan(coverage[0], coverage[2])
    }

    @MainActor
    func testVisibleSpacesTabsAndFoldControls() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let x = renderer.textOriginX, cell = renderer.cellWidth
        var row = RenderRow(number: 1, text: " \t", foldable: true)
        let initial = try await render(row, with: renderer)
        XCTAssertEqual(initial.ink(from: x, to: 360), 0)
        XCTAssertGreaterThan(initial.ink(from: renderer.gutterWidth - 11, to: renderer.gutterWidth - 2), 0)
        renderer.configure(fontSize: 14, dark: false, whitespace: true)
        row.folded = true
        let visible = try await render(row, with: renderer)
        XCTAssertGreaterThan(visible.ink(from: x, to: x + cell), 0)
        XCTAssertGreaterThan(visible.ink(from: x + cell, to: x + 4 * cell), 0)
        XCTAssertGreaterThan(visible.ink(from: x + 4 * cell, to: 360), 0)
    }

    @MainActor
    func testLigatureToggleAndScrolledASCIIWindow() async throws {
        let renderer = try XCTUnwrap(MetalRenderer())
        let row = RenderRow(number: 1, text: "firefly", caret: 7, extraCarets: [2])
        let font = try XCTUnwrap(NSFont(name: "Menlo-Regular", size: 14))
        renderer.configure(fontSize: 14, dark: false, fontName: font.fontName)
        let plain = try await render(row, with: renderer)
        let width = renderer.lineWidth(in: row.text)
        renderer.configure(fontSize: 14, dark: false, ligatures: true, fontName: font.fontName)
        let ligatures = try await render(row, with: renderer)
        XCTAssertLessThan(renderer.lineWidth(in: row.text), width)
        XCTAssertFalse(plain.pixels.elementsEqual(ligatures.pixels))
        for i in 0...7 {
            let x = renderer.xOffset(in: row.text, column: i)
            XCTAssertEqual(renderer.column(in: row.text, xOffset: x), i)
        }
        var slice = row
        slice.columnBase = 800_000
        slice.logicalColumns = 800_007
        let scrolled = try await render(slice, with: renderer, scroll: 800_000 * renderer.cellWidth)
        XCTAssertTrue(scrolled.pixels.elementsEqual(plain.pixels))
    }
}
