import XCTest
@testable import TACTIXForge

final class LanguageTests: XCTestCase {
    private func frame(_ body: String) -> Data {
        let header = "Content-Type: application/json\r\ncOntent-Length: \(body.utf8.count)\r\n\r\n"
        return Data((header + body).utf8)
    }

    func testEveryFrameSplitIncludingMultibyteCharacters() throws {
        let first = frame(#"{"text":"a🔥é"}"#)
        let second = frame(#"{"id":2}"#)
        for split in first.indices {
            var stream = LSPFrames()
            stream.append(first[..<split])
            XCTAssertNil(try stream.next())
            stream.append(first[split...] + second)
            XCTAssertEqual(try stream.next()?["text"] as? String, "a🔥é")
            XCTAssertEqual(try stream.next()?["id"] as? Int, 2)
            XCTAssertNil(try stream.next())
        }
    }

    func testInvalidLengthAndNonObjectFramesAreRejected() {
        for bytes in [
            Data("Content-Length: -1\r\n\r\n".utf8),
            Data("Content-Length: 999999999\r\n\r\n".utf8),
            Data(repeating: 65, count: 8200),
            frame("[]"), frame("{")
        ] {
            var stream = LSPFrames()
            stream.append(bytes)
            XCTAssertThrowsError(try stream.next())
        }
    }

    @MainActor
    func testUnsupportedFileCompletesWithoutStartingServer() async {
        let root = FileManager.default.temporaryDirectory
        let url = root.appendingPathComponent("notes.txt")
        let service = LanguageService(root: root)
        service.open(url, text: "notes")
        let items = await withCheckedContinuation { next in
            service.complete(url, line: 0, column: 5) { next.resume(returning: $0) }
        }
        XCTAssertTrue(items.isEmpty)
        service.shutdown()
    }

    @MainActor
    func testSourceKitDiagnosticsCompletionsAndIncrementalEdit() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TACTIX_FORGE_TEST_SOURCEKIT"] == "1",
                          "Set TACTIX_FORGE_TEST_SOURCEKIT=1 to launch the Xcode language server.")
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("TACTIX Forge test 🌐 \(UUID())", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let url = root.appendingPathComponent("Test.swift")
        let prefix = "let face = \"🌎\"; let answer: Int = "
        let invalid = "\"☁️\""
        let source = "let greeting = \"World\"\nprint(greeting.uppercased())\n" + prefix + invalid + "\n"
        try source.write(to: url, atomically: true, encoding: .utf8)

        let service = LanguageService(root: root)
        defer {
            service.close(url)
            service.shutdown()
        }
        let reported = expectation(description: "Swift type mismatch")
        var issue: LSPDiagnostic?
        service.onStatus = { XCTFail($0) }
        service.onDiagnostics = { target, reports in
            if target == url, issue == nil, let error = reports.first(where: { $0.severity == 1 && $0.line == 2 }) {
                issue = error
                reported.fulfill()
            }
        }
        service.open(url, text: source)
        await fulfillment(of: [reported], timeout: 20)
        let error = try XCTUnwrap(issue)
        XCTAssertEqual(error.column, prefix.utf16.count)
        XCTAssertEqual(error.endColumn, prefix.utf16.count + invalid.utf16.count)

        let column = "print(greeting.".utf16.count
        let items = await withCheckedContinuation { next in
            service.complete(url, line: 1, column: column) { next.resume(returning: $0) }
        }
        let item = try XCTUnwrap(items.first { $0.label == "uppercased()" })
        XCTAssertEqual(item.insertText, "uppercased()")
        XCTAssertEqual(item.edit?.column, column)

        let cleared = expectation(description: "Diagnostic cleared after replacement")
        service.onDiagnostics = { [weak service] target, reports in
            if target == url, reports.isEmpty {
                service?.onDiagnostics = nil
                cleared.fulfill()
            }
        }
        let range = LSPRange(line: 2, column: error.column, endLine: 2, endColumn: error.endColumn)
        service.change(url, range: range, text: "42")
        await fulfillment(of: [cleared], timeout: 10)
        try source.replacingOccurrences(of: invalid, with: "42").write(to: url, atomically: true, encoding: .utf8)
        service.save(url)
    }
}
