import CoreServices
import Foundation

/// Only relative paths from the watched directory reach the workspace.
/// Unreliable paths and dropped events fall back to a single complete rescan.
struct ProjectEvents: Sendable {
    var paths = Set<String>()
    var structureChanged = false
    var rescan = false

    mutating func record(_ path: String, structural: Bool) {
        guard !rescan else { return }
        paths.insert(path)
        structureChanged = structureChanged || structural
        if paths.count > 256 { self = ProjectEvents(rescan: true) }
    }

    mutating func merge(_ changes: ProjectEvents) {
        if changes.rescan { self = ProjectEvents(rescan: true) }
        for path in changes.paths { record(path, structural: changes.structureChanged) }
    }
}

/// Create the stream off the UI thread. The callback context has its own
/// lifetime so in-flight deliveries stay valid through stream invalidation.
final class ProjectMonitor: @unchecked Sendable {
    private final class Receiver {
        let prefix: String
        let notify: @Sendable (ProjectEvents) -> Void
        init(root: URL, notify: @escaping @Sendable (ProjectEvents) -> Void) {
            self.prefix = root.path == "/" ? "/" : root.path + "/"
            self.notify = notify
        }

        func receive(_ paths: [String], flags: UnsafePointer<FSEventStreamEventFlags>) {
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs |
                kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagKernelDropped |
                kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagEventIdsWrapped)
            let structural = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated |
                kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            var batch = ProjectEvents()
            for (i, absolute) in paths.enumerated() {
                if flags[i] & lost != 0 || !absolute.hasPrefix(prefix) {
                    batch = ProjectEvents(rescan: true)
                    break
                }
                let relative = String(absolute.dropFirst(prefix.count))
                let parts = relative.split(separator: "/")
                // In particular, querying Git status can update .git/index.
                guard !parts.contains(where: Self.ignored.contains) else { continue }
                let ignoreRule = parts.last == ".gitignore" || parts.last == ".ignore"
                batch.record(relative, structural: ignoreRule || flags[i] & structural != 0)
                if batch.rescan { break }
            }
            if batch.rescan || !batch.paths.isEmpty { notify(batch) }
        }

        static let ignored: Set<Substring> = [".git", ".DS_Store", ".build", "target", "node_modules", "DerivedData"]
    }

    private let stream: FSEventStreamRef

    init?(root: URL, notify: @escaping @Sendable (ProjectEvents) -> Void) {
        let sink = Receiver(root: root, notify: notify)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(sink).toOpaque(),
            retain: { pointer in
                if let pointer { _ = Unmanaged<Receiver>.fromOpaque(pointer).retain() }
                return pointer
            }, release: { pointer in
                if let pointer { Unmanaged<Receiver>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, raw, flags, _ in
            guard let info else { return }
            let sink = Unmanaged<Receiver>.fromOpaque(info).takeUnretainedValue()
            guard let paths = Unmanaged<NSArray>.fromOpaque(raw).takeUnretainedValue() as? [String],
                  paths.count == count else { sink.notify(ProjectEvents(rescan: true)); return }
            sink.receive(paths, flags: flags)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents)
        let result = withExtendedLifetime(sink) {
            FSEventStreamCreate(nil, callback, &context, [root.path] as CFArray,
                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, flags)
        }
        guard let result else { return nil }
        FSEventStreamSetDispatchQueue(result, DispatchQueue(label: "com.tactixengineering.forge.ProjectEvents", qos: .utility))
        guard FSEventStreamStart(result) else {
            FSEventStreamInvalidate(result)
            FSEventStreamRelease(result)
            return nil
        }
        stream = result
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
