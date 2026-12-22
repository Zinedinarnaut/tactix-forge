import Foundation
import XCTest
@testable import TACTIXForgeEngine

final class BatchTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/Batch.txt")

    private func edit(_ start: Int, _ length: Int, _ text: String) -> BufferEdit {
        BufferEdit(range: NSRange(location: start, length: length), text: text)
    }

    @MainActor func testSingleRevisionOriginalCoordinatesAndSharedInsertions() throws {
        let original = "A🌍x\r\nB🔐"
        let buffer = try RustBuffer(url: url, text: original)
        let snapshot = try buffer.snapshot()
        let revision = buffer.revision
        try buffer.replace([])
        XCTAssertEqual(buffer.revision, revision)
        try buffer.replace([edit(1, 2, "é"), edit(3, 1, "e\u{301}"),
                            edit(6, 0, "1"), edit(6, 0, "1"), edit(6, 0, "2"),
                            edit(6, 1, "β\0"), edit(7, 2, "")])
        XCTAssertEqual(buffer.revision, revision + 1)
        // Unicode-equivalent replacements must retain their exact UTF-8 bytes.
        XCTAssertEqual(try buffer.snapshot().data(), Data("Aée\u{301}\r\n112β\0".utf8))
        XCTAssertEqual(try snapshot.data(), Data(original.utf8))
        try buffer.replace([edit(0, 1, ""), edit(6, 3, "")])
        XCTAssertEqual(buffer.text(), "ée\u{301}\r\nβ\0")
    }

    @MainActor func testInvalidBatchesPreserveTextAndRevision() throws {
        let buffer = try RustBuffer(url: url, text: "a🌐bc")
        let revision = buffer.revision
        for edits in [[edit(2, 0, "bad"), edit(4, 1, "ok")],
                      [edit(0, 3, "a"), edit(1, 2, "b")],
                      [edit(3, 1, ""), edit(1, 0, "x")],
                      [edit(0, 0, "x"), edit(6, 0, "")],
                      [edit(0, 0, "x"), edit(1, Int.max, "y")]] {
            XCTAssertThrowsError(try buffer.replace(edits)) {
                XCTAssertEqual($0 as? EngineError, .invalidRange)
            }
            XCTAssertEqual(buffer.text(), "a🌐bc")
            XCTAssertEqual(buffer.revision, revision)
        }
    }

    @MainActor func testSnapshotOccurrencesAcrossChunksAndConcurrentEdits() async throws {
        let lead = String(repeating: "a", count: 16_383) + "🌐"
        let needle = "起\r\n" + String(repeating: "👩🏽‍💻", count: 1_400) + "\0\n"
        let start = lead.utf16.count, width = needle.utf16.count
        let buffer = try RustBuffer(url: url, text: lead + needle + needle)
        let snapshot = try buffer.snapshot()
        let scan = Task.detached { try snapshot.occurrences(of: needle, limit: Int.max) }
        try buffer.replace([edit(0, buffer.length, "aAaaaa")])
        let matches = try await scan.value
        XCTAssertEqual(matches, [NSRange(location: start, length: width),
                                 NSRange(location: start + width, length: width)])
        XCTAssertEqual(try buffer.occurrences(of: "aa", limit: 1), [NSRange(location: 2, length: 2)])
        XCTAssertEqual(try buffer.occurrences(of: "aa", limit: 5),
                       [NSRange(location: 2, length: 2), NSRange(location: 4, length: 2)])
        XCTAssertTrue(try buffer.occurrences(of: "", limit: 5).isEmpty)
        XCTAssertTrue(try buffer.occurrences(of: "a", limit: 0).isEmpty)
        XCTAssertTrue(try buffer.occurrences(of: "b", limit: 5).isEmpty)
    }

    func testCancelledScanThrows() async throws {
        let buffer = try RustBuffer(url: url, text: "a b c")
        let job = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try buffer.occurrences(of: "a", limit: 1)
        }
        do {
            _ = try await job.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testEndAndOffsetOnLargeRows() throws {
        let count = 1_000_000
        let buffer = try RustBuffer(url: url, text: String(repeating: "a", count: count) + "🌐\r\n\nend")
        XCTAssertEqual(buffer.end(0), count + 2)
        XCTAssertEqual(buffer.end(1), count + 4)
        XCTAssertEqual(buffer.end(2), buffer.length)
        XCTAssertEqual(buffer.end(Int.max), buffer.length)
        XCTAssertEqual(buffer.offset(line: 0, column: count + 1), count)
        XCTAssertEqual(buffer.offset(line: 0, column: Int.max), count + 2)
        XCTAssertEqual(buffer.offset(line: 1, column: 0), count + 4)
        XCTAssertEqual(buffer.offset(line: Int.max, column: Int.max), buffer.length)
    }
}
