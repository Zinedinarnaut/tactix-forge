import AppKit
import SwiftUI
import Metal
import XCTest
import TACTIXForgeEngine
@testable import TACTIXForge

/// The app entry point and external development services are unnecessary for
/// the native input, viewport, GPU and disk round trip.
final class EditorFlowTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TACTIXForge-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suite = "TACTIXForge.Tests.\(UUID())"
    }
    override func tearDownWithError() throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            if ContinuousClock.now >= deadline { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor func testOpenEditRenderSaveAndReopen() async throws {
        _ = NSApplication.shared
        let url = root.appendingPathComponent("Édit 🌏.swift")
        let before = "let count = 1\r\n// 🌐\r\n"
        try Data(before.utf8).write(to: url)
        let workspace = Workspace(preferences: try XCTUnwrap(UserDefaults(suiteName: suite)), servicesEnabled: false)
        defer { workspace.shutdown() }
        await workspace.open(url).value
        let tab = try XCTUnwrap(workspace.tab, workspace.message ?? "")
        XCTAssertNil(tab.doc.language)
        let surface = EditorSurface(tab: tab, active: true, onActivate: {})
        let host = NSHostingView(rootView: surface)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.makeFirstResponder(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        @MainActor func codeView(_ parent: NSView) -> CodeView? {
            if let view = parent as? CodeView { return view }
            for child in parent.subviews { if let view = codeView(child) { return view } }
            return nil
        }
        try await waitUntil { host.layoutSubtreeIfNeeded(); return codeView(host) != nil }
        let view = try XCTUnwrap(codeView(host))
        XCTAssertTrue(window.makeFirstResponder(view))
        XCTAssertEqual(view.accessibilityRange(forLine: 0), NSRange(location: 0, length: 15))
        try await waitUntil { tab.doc.buffer.parsed == tab.doc.revision }
        // Keep the caret in the same position in each image.
        view.setAccessibilitySelectedTextRange(.init(location: 13, length: 0))
        let original = try await renderedDigit(view, view.viewport())
        view.setAccessibilitySelectedTextRange(.init(location: 12, length: 1))
        XCTAssertEqual(view.accessibilitySelectedText(), "1")
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "7",
            charactersIgnoringModifiers: "7", isARepeat: false, keyCode: 26))
        view.keyDown(with: event)
        XCTAssertTrue(tab.doc.dirty)
        XCTAssertEqual(tab.column, 13)
        XCTAssertEqual(view.accessibilitySelectedTextRange(), NSRange(location: 13, length: 0))
        XCTAssertEqual(view.accessibilityString(for: .init(location: 12, length: 1)), "7")
        view.setAccessibilitySelectedTextRange(.init(location: 19, length: 0)) // inside the globe
        XCTAssertEqual(tab.column, 13)
        try await waitUntil { tab.doc.buffer.parsed == tab.doc.revision }
        let frame = view.viewport()
        XCTAssertEqual(frame.rows.map(\.text), ["let count = 7", "// 🌐", ""])
        XCTAssertEqual(frame.rows.first?.spans.first?.kind, 1)
        let edited = try await renderedDigit(view, frame)
        XCTAssertNotEqual(original, edited, "The Metal pixels for 1 must change after typing 7.")
        workspace.save()
        try await waitUntil { !tab.doc.saving }
        XCTAssertNil(workspace.message)
        XCTAssertFalse(tab.doc.dirty)
        workspace.close(tab, in: workspace.pane)
        XCTAssertTrue(workspace.docs.isEmpty)
        await workspace.open(url, line: 0, column: 13).value
        let reopened = try XCTUnwrap(workspace.tab)
        XCTAssertFalse(tab.doc === reopened.doc)
        let expected = "let count = 7\r\n// 🌐\r\n"
        XCTAssertEqual(try Data(contentsOf: url), Data(expected.utf8))
        XCTAssertEqual(reopened.doc.buffer.text(), expected)
        XCTAssertEqual(reopened.column, 13)
    }

    @MainActor private func renderedDigit(_ view: CodeView,
                                          _ frame: (rows: [RenderRow], top: CGFloat)) async throws -> [UInt32] {
        let renderer = view.renderer
        let device = try XCTUnwrap(renderer.layer.device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 600,
                                                                  height: 240, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        renderer.prepare(rows: frame.rows, top: frame.top, scrollX: 0, size: CGSize(width: 600, height: 240), scale: 1)
        renderer.encode(into: texture, buffer: buffer)
        buffer.commit()
        await buffer.completed()
        XCTAssertEqual(buffer.status, .completed, buffer.error?.localizedDescription ?? "")
        let width = Int(renderer.cellWidth * 3), height = Int(renderer.lineHeight)
        var pixels = [UInt32](repeating: 0, count: width * height)
        let region = MTLRegionMake2D(Int(renderer.textOriginX), Int(frame.top), width, height)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
        XCTAssertGreaterThan(Set(pixels).count, 5, "The keyword area should contain anti-aliased Metal glyphs.")
        let left = Int(ceil(view.point(at: 12).x))
        let right = Int(floor(view.point(at: 13).x))
        let digitWidth = right - left
        guard digitWidth > 0, left >= 0, right <= texture.width else {
            XCTFail("Expected a visible digit cell")
            return []
        }
        var digit = [UInt32](repeating: 0, count: digitWidth * height)
        let cell = MTLRegionMake2D(left, Int(frame.top), digitWidth, height)
        texture.getBytes(&digit, bytesPerRow: digitWidth * 4, from: cell, mipmapLevel: 0)
        XCTAssertGreaterThan(Set(digit).count, 2)
        return digit
    }

    @MainActor func testRejectsBinaryPasteWithoutChangingTheDocument() async throws {
        let url = root.appendingPathComponent("text.txt")
        try Data("unchanged".utf8).write(to: url)
        let doc = Document(url, file: try await DocumentIO().load(url), language: nil)
        let tab = EditorTab(doc)
        let previous = doc.revision
        XCTAssertFalse(doc.edit(.init(location: 0, length: 9), text: "x\0y", source: tab))
        XCTAssertEqual(doc.buffer.text(), "unchanged")
        XCTAssertEqual(doc.revision, previous)
        XCTAssertFalse(doc.dirty)
        XCTAssertFalse(doc.undo.canUndo)
    }

    @MainActor func testEditDuringSaveDoesNotMarkNewerTextClean() async throws {
        let url = root.appendingPathComponent("index.txt")
        try Data("A".utf8).write(to: url)
        let w = Workspace(preferences: try XCTUnwrap(UserDefaults(suiteName: suite)), servicesEnabled: false)
        defer { w.shutdown() }
        await w.open(url).value
        let tab = try XCTUnwrap(w.tab)
        XCTAssertTrue(tab.doc.edit(NSRange(location: 1, length: 0), text: "B", source: tab))
        w.save()
        XCTAssertTrue(tab.doc.saving)
        XCTAssertTrue(tab.doc.edit(NSRange(location: 2, length: 0), text: "C", source: tab))
        try await waitUntil { !tab.doc.saving }
        XCTAssertEqual(try Data(contentsOf: url), Data("AB".utf8))
        XCTAssertEqual(tab.doc.buffer.text(), "ABC")
        XCTAssertTrue(tab.doc.dirty)
        w.save()
        try await waitUntil { !tab.doc.saving }
        XCTAssertEqual(try Data(contentsOf: url), Data("ABC".utf8))
        XCTAssertFalse(tab.doc.dirty)
    }
}
