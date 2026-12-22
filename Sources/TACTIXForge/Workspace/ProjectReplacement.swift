import Foundation
import TACTIXForgeEngine

/// The sheet owns the specific on-disk matches being reviewed. A live search
/// can refresh without silently changing the set that the user approves.
struct ProjectReplacement: Identifiable, Sendable {
    struct File: Identifiable, Sendable {
        let path: String
        let url: URL
        let hits: [SearchHit]
        let stamp: FileStamp?
        let bytes: Int
        var id: String { path }
    }

    let id = UUID()
    let scope: ProjectScope
    let query: String
    let text: String
    let truncated: Bool
    let files: [File]
    // Bound the extra open documents, parser workers and undo history per review.
    static let maxFiles = 32
    static let byteBudget = 16 * 1024 * 1024

    static func prepare(root: URL, query: String, text: String, hits: [SearchHit]) async -> Self {
        await prepare(scope: ProjectScope([root]), query: query, text: text, hits: hits)
    }

    static func prepare(scope: ProjectScope, query: String, text: String, hits: [SearchHit]) async -> Self {
        let groups = Dictionary(grouping: hits, by: \.path)
        var files = [File]()
        for path in groups.keys.sorted() {
            if Task.isCancelled { break }
            let changes = (groups[path] ?? []).filter { !$0.matched.utf8.elementsEqual(text.utf8) }
            guard !changes.isEmpty else { continue }
            guard let url = scope.url(for: path) else { continue }
            let metadata = try? FileManager.default.attributesOfItem(atPath: url.path)
            let bytes = (metadata?[.size] as? NSNumber)?.intValue ?? 0
            let valid = metadata?[.type] as? FileAttributeType == .typeRegular
                && bytes <= 8 * 1024 * 1024 && url.resolvingSymlinksInPath().path == url.path
            let current = valid ? (try? FileStamp(url)) : nil
            let stamp = current == changes[0].stamp ? current : nil
            files.append(File(path: path, url: url, hits: changes, stamp: stamp, bytes: bytes))
        }
        return Self(scope: scope, query: query, text: text, truncated: hits.count == 500, files: files)
    }

    func fits(_ selected: [File]) -> Bool {
        guard !selected.isEmpty, selected.count <= Self.maxFiles,
              !text.utf8.contains(0), text.utf8.count <= Self.byteBudget else { return false }
        return selected.reduce(0) { $0 + $1.bytes + $1.hits.count * text.utf8.count } <= Self.byteBudget
    }
}

extension Workspace {
    /// A single undo step per document. Review never writes files. Keep a
    /// changed, unavailable or newly dirty file untouched and report its path.
    func applyReplacement(_ plan: ProjectReplacement, selected: Set<String>) async -> [String] {
        let files = plan.files.filter { selected.contains($0.path) }
        guard scope == plan.scope, plan.fits(files) else { return files.map(\.path) }
        let session = tracking
        var skipped = [String]()
        for file in files {
            guard !Task.isCancelled, session === tracking,
                  await applyFile(file, plan: plan, session: session) else {
                skipped.append(file.path)
                continue
            }
        }
        return skipped
    }

    private func applyFile(_ file: ProjectReplacement.File, plan: ProjectReplacement,
                           session: ProjectTracking) async -> Bool {
        let url = file.url
        guard let stamp = file.stamp else { return false }
        do {
            let reservation = try WorkspaceRegistry.reserve(url)
            defer { WorkspaceRegistry.release(reservation) }
            let location = try await io.resolve(url)
            guard !location.isDirectory, location.url == url, tracking === session else { return false }
            var loaded: LoadedFile?
            if docs[url] == nil {
                let before = try await Task.detached(priority: .utility) { try FileStamp(url) }.value
                guard stamp == before, !Task.isCancelled, tracking === session else { return false }
                let needsText = language != nil && ServerKind(url) != nil
                loaded = try await io.load(url, initialTextLimit: needsText ? 4 * 1024 * 1024 : nil)
            }
            let current = try await Task.detached(priority: .utility) { try FileStamp(url) }.value
            guard !Task.isCancelled, session === tracking, stamp == current,
                  !excludedFolders.contains(where: { file.path.hasPrefix($0 + "/") }) else { return false }
            let open = docs[url]
            guard open?.saving != true, open?.dirty != true, (open?.stamp ?? loaded?.stamp) == stamp,
                  let buffer = open?.buffer ?? loaded?.buffer else { return false }
            var edits = [BufferEdit]()
            for hit in file.hits {
                guard hit.line < buffer.count else { return false }
                let start = buffer.start(hit.line) + hit.column
                let range = NSRange(location: start, length: hit.length)
                guard NSMaxRange(range) <= buffer.end(hit.line),
                      try buffer.read(range).utf8.elementsEqual(hit.matched.utf8) else { return false }
                edits.append(BufferEdit(range: range, text: plan.text))
            }
            guard let doc = open ?? loaded.map({ Document(url, file: $0, language: language) }) else { return false }
            guard doc.editBatch(edits, source: nil) else {
                if open == nil { doc.language?.close(url) }
                return false
            }
            if open == nil {
                docs[url] = doc
                _ = pane.show(doc)
            }
            return true
        } catch { return false }
    }
}
