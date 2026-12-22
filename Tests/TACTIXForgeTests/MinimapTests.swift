import XCTest
import TACTIXForgeEngine
@testable import TACTIXForge

final class MinimapTests: XCTestCase {
    func testBoundedSamplesIncludeBothEnds() {
        let map = MinimapLayout(lines: 2_000_000, height: 4_096)
        XCTAssertEqual(map.samples, 2_048)
        XCTAssertEqual(map.sampleLine(0), 0)
        XCTAssertEqual(map.sampleLine(map.samples - 1), map.lines - 1)
        XCTAssertEqual(map.y(map.lines / 2), map.height / 2)
        XCTAssertEqual(map.y(map.lines + 1), map.height)
    }

    func testViewportRoundTripsThroughThumbCenter() {
        for count in [80, 800, 1_000_000] {
            let map = MinimapLayout(lines: count, height: 550)
            for first in [0, 1, count / 2, count - 20] {
                let marker = map.indicator(first: first, visible: 20)
                let center = (marker.lowerBound + marker.upperBound) / 2
                XCTAssertEqual(map.scrollTarget(center: center, visible: 20), first)
                XCTAssertGreaterThanOrEqual(marker.lowerBound, 0)
                XCTAssertLessThanOrEqual(marker.upperBound, map.height)
            }
            XCTAssertEqual(map.scrollTarget(center: -1, visible: 20), 0)
            XCTAssertEqual(map.scrollTarget(center: 600, visible: 20), count - 20)
        }
    }

    func testEmptyAndShortDocuments() {
        let empty = MinimapLayout(lines: 0, height: 0)
        XCTAssertEqual(empty.samples, 0)
        XCTAssertEqual(empty.scrollTarget(center: 0, visible: 1), 0)
        let short = MinimapLayout(lines: 4, height: 300)
        XCTAssertEqual(short.height, 12)
        XCTAssertEqual(short.samples, 4)
        XCTAssertEqual(short.indicator(first: 0, visible: 50), 0..<12)
        XCTAssertEqual(short.scrollTarget(center: 150, visible: 50), 0)
    }

    @MainActor func testDensityTruncatesAtScalarBoundaryAndRejectsStaleRevisions() async throws {
        let text = "\t" + String(repeating: "a", count: 94) + "🌐" + String(repeating: "x", count: 100_000)
        let buffer = try RustBuffer(url: URL(fileURLWithPath: "/fixture.txt"), text: text)
        let map = MinimapLayout(lines: 1, height: 100)
        let version = buffer.revision
        let frame = try MinimapDensity.build(buffer, id: UUID(), revision: version, layout: map, indent: 4)
        XCTAssertEqual(frame.path.boundingRect.minX, 4)
        XCTAssertEqual(frame.path.boundingRect.maxX, 96)
        try buffer.replace(NSRange(location: 0, length: 1), with: "X")
        XCTAssertThrowsError(try MinimapDensity.build(buffer, id: UUID(), revision: version, layout: map, indent: 4)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }
}
