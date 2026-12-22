import Foundation
import TACTIXForgeEngine

/// An immutable namespace shared by one index generation and its search
/// results. Keep paths relative in single-folder projects. In a multi-root
/// project even two folders with the same basename get distinct display IDs.
struct ProjectScope: Equatable, Sendable {
    struct Folder: Equatable, Sendable {
        let url: URL
        let prefix: String

        func relative(_ displayPath: String) -> String? {
            guard displayPath.hasPrefix(prefix) else { return nil }
            return String(displayPath.dropFirst(prefix.count))
        }

        func contains(_ item: URL) -> Bool {
            url.path == item.path || item.path.hasPrefix(url.path == "/" ? "/" : url.path + "/")
        }
    }

    let folders: [Folder]
    var urls: [URL] { folders.map(\.url) }
    init(_ roots: [URL]) {
        var names = Set<String>()
        folders = roots.map { url in
            guard roots.count > 1 else { return Folder(url: url, prefix: "") }
            let base = url.lastPathComponent
            var name = base, suffix = 1
            while !names.insert(name).inserted {
                suffix += 1
                name = "\(base) (\(suffix))"
            }
            return Folder(url: url, prefix: name + "/")
        }
    }

    func path(for url: URL) -> String? {
        guard let folder = folders.first(where: { $0.contains(url) }) else { return nil }
        if folder.url.path == url.path { return String(folder.prefix.dropLast()) }
        return folder.prefix + String(url.path.dropFirst(folder.url.path == "/" ? 1 : folder.url.path.count + 1))
    }

    func url(for path: String, directory: Bool = false) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("/"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        for folder in folders {
            if directory, folder.prefix == path + "/" { return folder.url }
            if let relative = folder.relative(path), !relative.isEmpty {
                return folder.url.appendingPathComponent(relative, isDirectory: directory)
            }
        }
        return nil
    }

    func entries(excluding paths: Set<String>) throws -> [String] {
        var result = [String]()
        for folder in folders {
            try Task.checkCancellation()
            let excluded = Set(paths.compactMap(folder.relative))
            let entries = try ProjectIndex.entries(in: folder.url, excluding: excluded)
            if folder.prefix.isEmpty { return entries }
            result.append(folder.prefix)
            result.append(contentsOf: entries.lazy.map { folder.prefix + $0 })
        }
        return result
    }

    func search(_ text: String, excluding paths: Set<String>) throws -> [SearchHit] {
        var results = [SearchHit]()
        for folder in folders {
            try Task.checkCancellation()
            let excluded = Set(paths.compactMap(folder.relative))
            let hits = try ProjectIndex.search(text, in: folder.url, excluding: excluded)
            for var hit in hits {
                hit.path = folder.prefix + hit.path
                results.append(hit)
                if results.count == 500 { return results }
            }
        }
        return results
    }

    func symbols(_ text: String, excluding paths: Set<String>) throws -> [ProjectSymbol] {
        var results = [ProjectSymbol]()
        let key = text.lowercased()
        func rank(_ item: ProjectSymbol) -> Int {
            let title = item.title.lowercased()
            return title == key ? 0 : title.hasPrefix(key) ? 1 : 2
        }
        for folder in folders {
            try Task.checkCancellation()
            let excluded = Set(paths.compactMap(folder.relative))
            let items = try ProjectIndex.symbols(text, in: folder.url, excluding: excluded)
            for var item in items {
                item.path = folder.prefix + item.path
                results.append(item)
            }
        }
        return Array(results.sorted { rank($0) < rank($1) }.prefix(100))
    }
}

enum ProjectFolderError: LocalizedError {
    case overlap
    var errorDescription: String? {
        "Choose a separate folder. This folder overlaps one already in the workspace."
    }
}
