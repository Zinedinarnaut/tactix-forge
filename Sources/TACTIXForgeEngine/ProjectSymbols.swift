import Foundation
internal import IdeCore

package struct ProjectSymbol: Decodable, Hashable, Sendable {
    package var path: String
    package let line: Int
    package let title: String
}

extension ProjectIndex {
    /// Searches saved Swift and Rust declarations. Run outside the main actor.
    package static func symbols(_ query: String, in root: URL,
                                excluding folders: Set<String> = []) throws -> [ProjectSymbol] {
        try RustBuffer.checkABI()
        try Task.checkCancellation()
        guard !query.utf8.contains(0) else { return [] }
        let excluded = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        let items: [ProjectSymbol] = try decode(ide_symbols(root.path, query, excluded, { Task.isCancelled }))
        try Task.checkCancellation()
        return items
    }
}
