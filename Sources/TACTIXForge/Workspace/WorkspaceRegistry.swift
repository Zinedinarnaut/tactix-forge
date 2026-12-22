import Foundation

/// Workspace windows own their lifetimes. The registry tracks live windows
/// and path reservations while disk operations are suspended off the main actor.
@MainActor enum WorkspaceRegistry {
    private static let windows = NSHashTable<Workspace>.weakObjects()
    static var all: [Workspace] { windows.allObjects }
    static func register(_ workspace: Workspace) { windows.add(workspace) }
    static func unregister(_ workspace: Workspace) { windows.remove(workspace) }

    private static var pending = [UUID: URL]()
    private static var moving = [URL]()

    // Conservatively treat differently cased spellings as aliases on APFS.
    private static func contains(_ ancestor: URL, _ candidate: URL) -> Bool {
        let parent = ancestor.path.lowercased(), path = candidate.path.lowercased()
        return parent == path || path.hasPrefix(parent + "/")
    }

    static func inUse(_ source: URL) -> Bool {
        if pending.values.contains(where: { contains(source, $0) }) { return true }
        return all.contains { owner in
            if owner.scope.urls.contains(where: { contains(source, $0) }) { return true }
            return owner.docs.keys.contains { contains(source, $0) }
        }
    }

    static func reserve(_ url: URL) throws -> UUID {
        guard !moving.contains(where: { contains($0, url) }) else { throw NavigatorFileError.busy }
        let id = UUID()
        pending[id] = url
        return id
    }

    static func release(_ id: UUID) { pending[id] = nil }

    static func beginRename(from source: URL, to destination: URL) throws {
        guard moving.isEmpty, !inUse(source), !inUse(destination) else { throw NavigatorFileError.busy }
        moving = [source, destination]
    }

    static func endRename() { moving.removeAll() }
}
