import Metal
import QuartzCore
import XCTest
@testable import TACTIXForge

/// Run with TACTIX_FORGE_BENCHMARKS=1 in a Release build on a Metal-capable Mac.
/// These are component timings. They exclude disk I/O, Rust, input dispatch,
/// drawable acquisition, window composition and display refresh.
final class MetalPerformanceTests: XCTestCase {
    private let warmups = 12
    private let samples = 120

    @MainActor
    func testViewportAndOffscreenMetal() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TACTIX_FORGE_BENCHMARKS"] == "1",
                          "Set TACTIX_FORGE_BENCHMARKS=1 to collect renderer baselines")
        let renderer = try XCTUnwrap(MetalRenderer())
        renderer.configure(fontSize: 14, dark: false)
        let device = try XCTUnwrap(renderer.layer.device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let rows = (101...140).map { number -> RenderRow in
            let text = "let total\(number) = compute(values, scale: 0.25, label: \"資料 🧰\") // aggregate rows"
            let styles = [("let", 1), ("compute", 6), ("0.25", 4), ("\"資料 🧰\"", 2), ("// aggregate rows", 3)]
            let spans = styles.map { RenderSpan(range: (text as NSString).range(of: $0.0), kind: $0.1) }
            var row = RenderRow(number: number, text: text, spans: spans)
            if number == 110 { row.selection = NSRange(location: 4, length: 8) }
            if number == 120 { row.diagnostics = [NSRange(location: 15, length: 7)] }
            if number == 121 { row.current = true; row.caret = 12 }
            return row
        }
        let size = CGSize(width: 1200, height: renderer.lineHeight * CGFloat(rows.count))
        let width = Int(size.width * 2), height = Int(size.height * 2)
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        print("TACTIX_FORGE_BENCHMARK device=\(device.name) build=\(configuration) rows=\(rows.count) font_pt=14 " +
              "pixels=\(width)x\(height) scale=2 warmups=\(warmups) samples=\(samples)")

        for changed in [false, true] {
            var milliseconds = [Double]()
            for i in 0..<(warmups + samples) {
                var frame = rows
                // A distinct line each iteration causes one new Core Text layout.
                // Fixture creation and string mutation stay outside the timed region.
                if changed { frame[20].text += " \(1000 + i)" }
                let start = DispatchTime.now().uptimeNanoseconds
                renderer.prepare(rows: frame, top: 0, scrollX: 0, size: size, scale: 2)
                let end = DispatchTime.now().uptimeNanoseconds
                if i >= warmups { milliseconds.append(Double(end - start) / 1e6) }
            }
            report(changed ? "prepare_changed_row" : "prepare_cached", milliseconds)
        }

        // One command buffer in flight. Reuse the target and read the first
        // keyword back on every iteration to verify the shader ran.
        renderer.prepare(rows: rows, top: 0, scrollX: 0, size: size, scale: 2)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let region = MTLRegionMake2D(Int(renderer.textOriginX * 2), 0, 64, 44)
        var pixels = [SIMD4<UInt8>](repeating: .zero, count: 64 * 44)
        var wall = [Double](), gpu = [Double]()
        for i in 0..<(warmups + samples) {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            let start = DispatchTime.now().uptimeNanoseconds
            renderer.encode(into: target, buffer: buffer)
            buffer.commit()
            await buffer.completed()
            target.getBytes(&pixels, bytesPerRow: 64 * 4, from: region, mipmapLevel: 0)
            let end = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(buffer.status, .completed, buffer.error?.localizedDescription ?? "")
            XCTAssertTrue(pixels.contains { Int($0.z) - Int($0.y) > 60 })
            XCTAssertGreaterThan(buffer.gpuEndTime, buffer.gpuStartTime)
            if i >= warmups {
                wall.append(Double(end - start) / 1e6)
                gpu.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            }
        }
        report("encode_commit_await_readback_64x44", wall)
        report("gpu_command_buffer", gpu)
    }

    private func report(_ metric: String, _ durations: [Double]) {
        XCTAssertEqual(durations.count, samples)
        let sorted = durations.sorted()
        func nearestRank(_ percent: Int) -> String {
            let rank = (percent * samples + 99) / 100
            return String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), sorted[rank - 1])
        }
        print("TACTIX_FORGE_BENCHMARK metric=\(metric) p50_ms=\(nearestRank(50)) p95_ms=\(nearestRank(95))")
    }
}
