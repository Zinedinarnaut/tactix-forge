import Foundation

/// Zero-based positions in UTF-16 code units, as used by both AppKit and LSP.
struct LSPRange: Hashable {
    let line, column, endLine, endColumn: Int
}

struct LSPDiagnostic: Hashable {
    let line, column, endLine, endColumn, severity: Int
    let message: String
}

struct LSPCompletion: Hashable {
    let label, detail, insertText: String
    let edit: LSPRange?
}

/// One workspace, one lazy process per language. No editor or view references.
@MainActor
final class LanguageService {
    var onDiagnostics: ((URL, [LSPDiagnostic]) -> Void)?
    var onStatus: ((String) -> Void)?
    private var sessions: [ServerKind: LanguageSession] = [:]
    private let root: URL

    init(root: URL) { self.root = root }

    func open(_ url: URL, text: String) {
        guard let kind = ServerKind(url) else { return }
        if sessions[kind] == nil {
            sessions[kind] = LanguageSession(root: root, kind: kind, diagnostics: { [weak self] url, reports in
                self?.onDiagnostics?(url, reports)
            }, status: { [weak self] message in
                self?.onStatus?(message)
            })
        }
        sessions[kind]?.open(url, text: text)
    }

    func change(_ url: URL, text: String) {
        session(url)?.change(url, range: nil, text: text)
    }

    /// The range belongs to the document immediately before applying this edit.
    func change(_ url: URL, range: LSPRange, text: String) {
        session(url)?.change(url, range: range, text: text)
    }

    func change(_ url: URL, changes: [(LSPRange, String)]) {
        session(url)?.change(url, changes: changes)
    }

    func save(_ url: URL) { session(url)?.save(url) }
    func close(_ url: URL) { session(url)?.close(url) }

    func complete(_ url: URL, line: Int, column: Int, completion: @escaping ([LSPCompletion]) -> Void) {
        guard let server = session(url) else { completion([]); return }
        server.complete(url, line: line, column: column, completion: completion)
    }

    func shutdown() {
        for server in sessions.values { server.shutdown() }
        sessions.removeAll()
    }

    deinit {
        for server in sessions.values { server.shutdown() }
    }

    private func session(_ url: URL) -> LanguageSession? {
        ServerKind(url).flatMap { sessions[$0] }
    }
}

enum ServerKind: String {
    case swift, rust

    init?(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "swift": self = .swift
        case "rs": self = .rust
        default: return nil
        }
    }

    var name: String { self == .swift ? "SourceKit-LSP" : "rust-analyzer" }
    var help: String {
        self == .swift ? "Check your Xcode toolchain." : "Install with rustup component add rust-analyzer."
    }
}
