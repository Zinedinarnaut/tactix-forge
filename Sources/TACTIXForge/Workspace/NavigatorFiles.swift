import Darwin
import Foundation
import TACTIXForgeEngine

enum NavigatorFileError: LocalizedError {
    case name, outsideProject, busy, changed, exists, drop

    var errorDescription: String? {
        switch self {
        case .name: "Enter a single file or folder name without slashes, colons or control characters."
        case .outsideProject: "Choose a location in the active workspace."
        case .busy: "Close the item and any files or workspaces inside it in every TACTIX Forge window, then try again."
        case .changed: "The item changed while you were renaming it. Refresh the workspace and try again."
        case .exists: "An item with that name already exists. Choose a different name."
        case .drop: "Drop one local folder or one or more local text files."
        }
    }
}

struct NavigatorFilePrompt: Identifiable {
    let id = UUID()
    let folder: URL
    var source: URL?
    var stamp: FileStamp?

    var title: String { source == nil ? "New Folder" : "Rename" }
    var initialName: String { source?.lastPathComponent ?? "" }
}

/// Restrict operations to single directory entries under an existing, non-link
/// parent. The kernel enforces destination exclusivity even when another writer
/// creates the same name after the dialog appears.
private enum NavigatorDisk {
    static func destination(in folder: URL, root: URL?, name: String, directory: Bool) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ![".", "..", ".git", ".DS_Store"].contains(name),
              !name.contains("/"), !name.contains(":"), name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw NavigatorFileError.name }
        guard let root, folder.isFileURL, folder.standardizedFileURL.path == folder.path,
              folder.path == root.path || folder.path.hasPrefix(root.path == "/" ? "/" : root.path + "/")
        else { throw NavigatorFileError.outsideProject }
        return folder.appendingPathComponent(name, isDirectory: directory)
    }

    static func perform(parent: URL, name: String, rename: (URL, FileStamp)? = nil) throws {
        // Foundation can spell /private/var as /var even after URL resolution.
        // Expand only system aliases. Never resolve links inside the project.
        let path = parent.path
        let alias = ["/var", "/tmp", "/etc"].first { path == $0 || path.hasPrefix($0 + "/") }
        let directory = alias == nil ? path : "/private" + path
        let fd = Darwin.open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }
        let status: Int32
        if let (source, expected) = rename {
            let original = source.lastPathComponent
            var info = stat()
            guard try FileStamp(source) == expected,
                  fstatat(fd, original, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_ino == expected.inode, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else {
                throw NavigatorFileError.changed
            }
            status = renameatx_np(fd, original, fd, name, UInt32(RENAME_EXCL))
        } else {
            status = mkdirat(fd, name, 0o777)
        }
        guard status == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY { throw NavigatorFileError.exists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

extension Workspace {
    func requestRename(_ item: URL) {
        guard !WorkspaceRegistry.inUse(item) else { message = NavigatorFileError.busy.localizedDescription; return }
        let session = tracking
        Task {
            do {
                let stamp = try await Task.detached(priority: .userInitiated) { try FileStamp(item) }.value
                guard tracking === session else { return }
                filePrompt = NavigatorFilePrompt(folder: item.deletingLastPathComponent(), source: item, stamp: stamp)
            } catch { if tracking === session { message = error.localizedDescription } }
        }
    }

    func createFolder(in parent: URL, name: String) async throws {
        let destination = try NavigatorDisk.destination(in: parent, root: scope.folders.first { $0.contains(parent) }?.url, name: name, directory: true)
        let reservation = try WorkspaceRegistry.reserve(destination)
        defer { WorkspaceRegistry.release(reservation) }
        try await Task.detached(priority: .userInitiated) {
            try NavigatorDisk.perform(parent: parent, name: name)
        }.value
        notifyChange(destination: destination)
    }

    func rename(_ source: URL, to name: String, expecting stamp: FileStamp) async throws {
        let parent = source.deletingLastPathComponent()
        let destination = try NavigatorDisk.destination(in: parent, root: scope.folders.first { $0.contains(parent) }?.url, name: name,
                                                        directory: source.hasDirectoryPath)
        guard source.standardizedFileURL.path == source.path,
              source.lastPathComponent != ".", source.lastPathComponent != "..",
              source.path != root?.path else { throw NavigatorFileError.outsideProject }
        try WorkspaceRegistry.beginRename(from: source, to: destination)
        defer { WorkspaceRegistry.endRename() }
        try await Task.detached(priority: .userInitiated) {
            try NavigatorDisk.perform(parent: parent, name: name, rename: (source, stamp))
        }.value
        notifyChange(destination: destination, previous: source)
    }

    private func notifyChange(destination: URL, previous: URL? = nil) {
        for owner in WorkspaceRegistry.all {
            guard let relative = owner.scope.path(for: destination) else { continue }
            var events = ProjectEvents(paths: [relative], structureChanged: true)
            if let previous, let old = owner.scope.path(for: previous) {
                events.record(old, structural: true)
                owner.folderMoved(from: old, to: relative)
            }
            // Coalesce the kernel's own events with the explicit notification.
            owner.tracking.enqueue(events)
        }
    }
}
