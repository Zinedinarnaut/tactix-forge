import XCTest
import Foundation
@testable import TACTIXForgeEngine

final class DocumentIOTests: XCTestCase {
    private let io = DocumentIO()
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @MainActor func testBOMFirstLineEndingAndExecutableModeSurviveSave() async throws {
        let url = root.appendingPathComponent("Script.swift")
        let original = Data("\u{FEFF}let x = 1\r\n// 🌍\n".utf8)
        try original.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: url.path)
        let file = try await io.load(url, initialTextLimit: original.count)
        XCTAssertTrue(file.hasBOM)
        XCTAssertEqual(file.buffer.row(0), "let x = 1")
        XCTAssertEqual(file.initialText, file.buffer.text())
        XCTAssertEqual(file.newline, "\r\n")
        try file.buffer.replace(.init(location: 8, length: 1), with: "24")
        let saved = try await io.save(file.buffer.snapshot(), to: url, expecting: file.stamp, hasBOM: file.hasBOM)
        XCTAssertEqual(saved, try FileStamp(url))
        XCTAssertEqual(try Data(contentsOf: url), Data("\u{FEFF}let x = 24\r\n// 🌍\n".utf8))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o750)
    }

    func testSecondRepresentationIsOptInAndByteLimited() async throws {
        let url = root.appendingPathComponent("fixture.swift")
        try Data("🌐".utf8).write(to: url)
        let plain = try await io.load(url)
        let capped = try await io.load(url, initialTextLimit: 3)
        let exact = try await io.load(url, initialTextLimit: 4)
        XCTAssertNil(plain.initialText)
        XCTAssertNil(capped.initialText)
        XCTAssertEqual(exact.initialText, "🌐")
        XCTAssertEqual(capped.buffer.text(), "🌐")
    }

    func testInvalidTextAndSpecialFilesAreRejected() async throws {
        let url = root.appendingPathComponent("input")
        for data in [Data([0xc3, 0x28]), Data([97, 0, 98])] {
            try data.write(to: url)
            do { _ = try await io.load(url); XCTFail("Invalid contents accepted") }
            catch { XCTAssertEqual(error as? EngineError, .invalidText) }
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
        let fifo = root.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        do { _ = try await io.resolve(fifo); XCTFail("Named pipe accepted") }
        catch { XCTAssertEqual(error as? DocumentIOError, .notRegular) }
    }

    func testCreateIsExclusiveAndEmptyDataIsValid() async throws {
        let url = root.appendingPathComponent("empty.txt")
        try await io.create(url)
        let file = try await io.load(url)
        XCTAssertEqual(file.buffer.count, 1)
        XCTAssertTrue(try file.buffer.snapshot().data().isEmpty)
        _ = try await io.save(file.buffer.snapshot(), to: url, expecting: file.stamp, hasBOM: false)
        try Data("keep".utf8).write(to: url)
        do { try await io.create(url); XCTFail("Overwrote existing file") } catch {}
        XCTAssertEqual(try Data(contentsOf: url), Data("keep".utf8))
    }

    func testSymlinkReplacementConflictDoesNotTouchTarget() async throws {
        let url = root.appendingPathComponent("file.txt"), other = root.appendingPathComponent("other.txt")
        try Data("one".utf8).write(to: url)
        try Data("two".utf8).write(to: other)
        let file = try await io.load(url)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: other)
        do {
            _ = try await io.save(file.buffer.snapshot(), to: url, expecting: file.stamp, hasBOM: false)
            XCTFail("Unexpectedly replaced a link")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: other), Data("two".utf8))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: url.path), other.path)
    }
}
