import AppKit
import Metal
import XCTest
import TACTIXForgeEngine
@testable import TACTIXForge

final class EditorLatencyTests: XCTestCase {
    /// Includes AppKit key interpretation, the FFI edit, undo registration, viewport
    /// preparation, encoding and waiting for an offscreen command buffer. Excludes
    /// event routing, the SwiftUI update cycle, drawable acquisition and display.
    @MainActor func testKeyToOffscreenCompletion() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TACTIX_FORGE_BENCHMARKS"] == "1")
        _ = NSApplication.shared
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).swift")
        let line = "let answer = 42 // " + String(repeating: "a", count: 44) + "\n"
        XCTAssertEqual(line.utf8.count, 64)
        try Data(String(repeating: line, count: 16_384).utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = try await DocumentIO().load(url)
        let doc = Document(url, file: loaded, language: nil)
        let tab = EditorTab(doc)
        let view = try XCTUnwrap(CodeView(tab: tab, activate: {}))
        let renderer = view.renderer
        let size = CGSize(width: 1200, height: 880)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = view
        defer { window.makeFirstResponder(nil); window.contentView = nil }
        XCTAssertTrue(window.makeFirstResponder(view))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "x",
            charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
        let device = try XCTUnwrap(renderer.layer.device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2400,
                                                                  height: 1760, mipmapped: false)
        descriptor.usage = .renderTarget
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let deadline = ContinuousClock.now + .seconds(30)
        while doc.buffer.parsed != doc.revision {
            guard ContinuousClock.now < deadline else { return XCTFail("Parser did not become ready") }
            try await Task.sleep(for: .milliseconds(10))
        }
        tab.jump(line: 8192, column: 20)
        let warmup = 12, samples = 120
        var editing = [UInt64](), full = [UInt64]()
        for i in 0..<(warmup + samples) {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let start = DispatchTime.now().uptimeNanoseconds
            view.keyDown(with: event)
            let edited = DispatchTime.now().uptimeNanoseconds
            view.update(revision: doc.revision, selection: tab.selection, focus: nil,
                        reveal: tab.revealRequest, diagnostics: [], popup: false)
            let frame = view.viewport()
            renderer.prepare(rows: frame.rows, top: frame.top, scrollX: tab.scroll.x, size: size, scale: 2)
            renderer.encode(into: texture, buffer: command)
            command.commit()
            await command.completed()
            let finish = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(command.status, .completed)
            XCTAssertTrue(frame.rows.contains { $0.number == 8193 && $0.text.contains("x") })
            XCTAssertEqual(tab.column, 21 + i)
            if i >= warmup {
                editing.append(edited - start)
                full.append(finish - start)
            }
        }
        for (name, measurements) in [("key_to_edit", editing), ("key_to_offscreen_completion", full)] {
            let sorted = measurements.sorted()
            let median = Double(sorted[(samples + 1) / 2 - 1]) / 1e6
            let p95 = Double(sorted[(samples * 95 + 99) / 100 - 1]) / 1e6
            print("TACTIX_FORGE_BENCHMARK metric=\(name) p50_ms=\(median) p95_ms=\(p95) samples=\(samples) file_bytes=1048576")
        }
    }
}
