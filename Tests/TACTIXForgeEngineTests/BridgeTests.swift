import Foundation
import XCTest
import IdeCore
@testable import TACTIXForgeEngine

final class BridgeTests: XCTestCase {
    func testContractAndErrors() throws {
        XCTAssertEqual(ide_abi_version(), IDE_CORE_ABI_VERSION)
        XCTAssertNil(ide_snapshot(nil))
        XCTAssertEqual(ide_last_error(), IDE_INVALID_ARGUMENT)
        XCTAssertThrowsError(try RustBuffer(url: URL(fileURLWithPath: "/test"), utf8: Data([0xff]))) {
            XCTAssertEqual($0 as? EngineError, .invalidText)
        }
        let buffer = try RustBuffer(url: URL(fileURLWithPath: "/test"), text: "A🌐\0\r\nB")
        XCTAssertEqual(buffer.count, 2)
        XCTAssertEqual(buffer.start(1), 6)
        XCTAssertEqual(buffer.offset(line: 0, column: 2), 1)
        XCTAssertEqual(try buffer.read(NSRange(location: 1, length: 3)), "🌐\0")
        XCTAssertThrowsError(try buffer.read(.init(location: 2, length: 1)))
        XCTAssertThrowsError(try buffer.read(.init(location: NSNotFound, length: 5)))
        XCTAssertEqual(try buffer.snapshot().data(), Data("A🌐\0\r\nB".utf8))
    }

    @MainActor func testInvalidEditPreservesStateAndConcurrentSnapshots() async throws {
        let source = "🙂" + String(repeating: "abc\n", count: 2000)
        let buffer = try RustBuffer(url: URL(fileURLWithPath: "/test"), text: source)
        let version = buffer.revision
        for range in [NSRange(location: -1, length: 2), NSRange(location: 1, length: 0),
                      NSRange(location: 10, length: Int.max), NSRange(location: NSNotFound, length: 0)] {
            XCTAssertThrowsError(try buffer.replace(range, with: "bad"))
            XCTAssertEqual(buffer.revision, version)
        }
        let snapshot = try buffer.snapshot()
        try await withThrowingTaskGroup(of: Data.self) { group in
            for _ in 0..<32 {
                group.addTask { try snapshot.data() }
                try buffer.replace(NSRange(location: 2, length: 0), with: "a")
            }
            for try await bytes in group { XCTAssertEqual(bytes, Data(source.utf8)) }
        }
        XCTAssertEqual(buffer.length, source.utf16.count + 32)
    }
}
