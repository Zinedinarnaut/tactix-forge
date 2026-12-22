import Foundation
internal import IdeCore

package struct SearchHit: Decodable, Identifiable, Sendable {
    package var path: String
    package let line, column, length: Int
    package let preview: String
    /// Exact case and spelling on disk at search time, used to validate a replacement.
    package let matched: String
    package fileprivate(set) var stamp: FileStamp?
    private enum CodingKeys: String, CodingKey { case path, line, column, length, preview, matched }
    package var id: String { "\(path):\(line):\(column)" }
}

package enum ProjectIndex {
    /// Directories have a trailing slash. Symlinks and special files are omitted.
    package static func entries(in root: URL, excluding folders: Set<String>) throws -> [String] {
        try RustBuffer.checkABI()
        try Task.checkCancellation()
        let excluded = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        let entries: [String] = try decode(ide_tree(root.path, excluded, { Task.isCancelled }))
        try Task.checkCancellation()
        return entries
    }

    package static func files(in root: URL, excluding folders: Set<String> = []) throws -> [String] {
        try RustBuffer.checkABI()
        try Task.checkCancellation()
        let excluded = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        let paths: [String] = try decode(ide_index_filtered(root.path, excluded, { Task.isCancelled }))
        try Task.checkCancellation()
        return paths
    }

    package static func search(_ query: String, in root: URL, excluding folders: Set<String> = []) throws -> [SearchHit] {
        try RustBuffer.checkABI()
        try Task.checkCancellation()
        let excluded = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        var hits: [SearchHit] = try decode(ide_search_filtered(root.path, query, 500, excluded, { Task.isCancelled }))
        // The Rust walker groups matches by path. Capture one stamp per
        // matching file before publishing the results to the review sheet.
        var lastPath: String?, stamp: FileStamp?
        for i in hits.indices {
            if hits[i].path != lastPath {
                try Task.checkCancellation()
                lastPath = hits[i].path
                stamp = try? FileStamp(root.appendingPathComponent(hits[i].path, isDirectory: false))
            }
            hits[i].stamp = stamp
        }
        try Task.checkCancellation()
        return hits
    }

    static func decode<T: Decodable>(_ ptr: UnsafeMutablePointer<CChar>?) throws -> T {
        guard let ptr else { throw EngineError.last() }
        defer { ide_string_free(ptr) }
        try Task.checkCancellation()
        let data = Data(bytesNoCopy: ptr, count: strlen(ptr), deallocator: .none)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
