import Foundation

struct GitChange: Identifiable, Hashable {
    let path: String
    let code: String
    var id: String { path }
    var staged: Bool { code.first != " " && code.first != "?" }
    var unstaged: Bool { code.last != " " }
    var label: String {
        switch code.trimmingCharacters(in: .whitespaces) {
        case "??": "Untracked"
        case "M": "Modified"
        case "D": "Deleted"
        case "A": "Added"
        case "UU": "Conflict"
        default: code
        }
    }
}

struct GitState {
    let root: URL
    let branch: String
    let changes: [GitChange]

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    // Run from a background task. Paths are literal arguments, never shell syntax.
    private static func git(_ root: URL, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "--literal-pathspecs", "-C", root.path,
                             "-c", "core.fsmonitor=false"] + arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: result, as: UTF8.self)
        guard process.terminationStatus == 0 else { throw Failure(errorDescription: text) }
        return text
    }

    static func load(_ folder: URL) throws -> GitState {
        let base = try git(folder, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .newlines)
        let output = try git(folder, ["status", "-z", "--branch", "--no-renames", "--untracked-files=all", "--", "."])
        let fields = output.split(separator: "\0")
        let title = String(fields.first?.dropFirst(3) ?? "").components(separatedBy: "...")[0]
        let changes = fields.dropFirst().compactMap { value -> GitChange? in
            guard value.count > 3 else { return nil }
            return GitChange(path: String(value.dropFirst(3)), code: String(value.prefix(2)))
        }
        return GitState(root: URL(fileURLWithPath: base, isDirectory: true),
                        branch: title.replacingOccurrences(of: "No commits yet on ", with: ""), changes: changes)
    }

    func setStaged(_ staged: Bool, path: String) throws {
        _ = try Self.git(root, [staged ? "add" : "reset", "--", path])
    }

    func diff(_ change: GitChange, staged: Bool) throws -> String {
        try Self.git(root, ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]
                     + (staged ? ["--cached"] : []) + ["--", change.path])
    }
}

struct DiffPreview: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}
