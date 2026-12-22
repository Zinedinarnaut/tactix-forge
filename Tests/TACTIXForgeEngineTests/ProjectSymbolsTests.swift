import Foundation
import XCTest
@testable import TACTIXForgeEngine

final class ProjectSymbolsTests: XCTestCase {
    func testSymbolLookupExclusionsRankingAndRescan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let excluded = root.appendingPathComponent("Excluded")
        try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("Editor.swift")
        let other = excluded.appendingPathComponent("Other.rs")
        try Data("// struct FakeEditor {}\r\nstruct EditorView {\r\n func showEditor() {}\r\n}".utf8)
            .write(to: main)
        try Data("struct Editor;".utf8).write(to: other)
        let all = try ProjectIndex.symbols("eDItor", in: root)
        XCTAssertEqual(all.map(\.title), ["Editor", "EditorView", "showEditor"])
        XCTAssertEqual(all.map(\.line), [0, 1, 2])
        XCTAssertEqual(all.map(\.path), ["Excluded/Other.rs", "Editor.swift", "Editor.swift"])
        let filtered = try ProjectIndex.symbols("editor", in: root, excluding: ["Excluded"])
        XCTAssertEqual(filtered, Array(all.dropFirst()))
        try Data("struct WindowView {}".utf8).write(to: main, options: .atomic)
        XCTAssertTrue(try ProjectIndex.symbols("editor", in: root, excluding: ["Excluded"]).isEmpty)
        XCTAssertEqual(try ProjectIndex.symbols("window", in: root).first?.title, "WindowView")
    }
}
