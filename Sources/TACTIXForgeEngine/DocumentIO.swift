import Foundation
import Synchronization

/// File identity plus nanosecond timestamps. A replaced inode and in-place
/// changes with a restored modification date must both invalidate a save.
package struct FileStamp: Sendable, Equatable {
    package let inode: UInt64
    private let device: dev_t
    private let modified, changed: Int
    private let modifiedNS, changedNS: Int
    private let size: off_t
    fileprivate let mode: mode_t

    package init(_ url: URL) throws {
        var info = stat()
        guard url.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        inode = info.st_ino
        device = info.st_dev
        modified = info.st_mtimespec.tv_sec
        modifiedNS = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNS = info.st_ctimespec.tv_nsec
        size = info.st_size
        mode = info.st_mode
    }

    fileprivate var regular: Bool { mode & S_IFMT == S_IFREG }
    fileprivate var directory: Bool { mode & S_IFMT == S_IFDIR }
}

package struct LoadedFile: Sendable {
    package let buffer: RustBuffer
    package let stamp: FileStamp
    /// Decoded once, off the main actor, only when a consumer requests it.
    package let initialText: String?
    package let newline: String
    package let hasBOM: Bool

    fileprivate static let marker = Data([0xEF, 0xBB, 0xBF])

    static func read(_ url: URL, initialTextLimit: Int?) throws -> Self {
        let stamp = try FileStamp(url)
        guard stamp.regular else { throw DocumentIOError.notRegular }
        let data = try Data(contentsOf: url)
        guard try FileStamp(url) == stamp else { throw DocumentIOError.changed }
        guard !data.contains(0) else { throw EngineError.invalidText }
        let hasBOM = data.starts(with: marker)
        let payload = data.dropFirst(hasBOM ? marker.count : 0)
        let buffer = try RustBuffer(url: url, utf8: payload)
        let firstLF = payload.firstIndex(of: 10)
        let crlf = firstLF.map { $0 > payload.startIndex && payload[$0 - 1] == 13 } ?? false
        let includeText = initialTextLimit.map { payload.count <= $0 } ?? false
        return Self(buffer: buffer, stamp: stamp,
                    initialText: includeText ? String(decoding: payload, as: UTF8.self) : nil,
                    newline: crlf ? "\r\n" : "\n", hasBOM: hasBOM)
    }
}

package enum DocumentIOError: LocalizedError {
    case changed, notRegular, notDirectory
    package var errorDescription: String? {
        switch self {
        case .changed: "The file changed on disk. Copy any unsaved edits before reopening the file."
        case .notRegular: "Only regular UTF-8 text files can be opened."
        case .notDirectory: "This location is no longer a folder."
        }
    }
}

package struct FileLocation: Sendable {
    package let url: URL
    package let isDirectory: Bool
}

/// Serializes blocking Foundation calls away from the main actor and from
/// Swift's cooperative executor. Writes do not queue behind large file reads.
package final class DocumentIO: Sendable {
    private let reader = DispatchQueue(label: "com.tactixengineering.forge.FileReader", qos: .userInitiated)
    private let writer = DispatchQueue(label: "com.tactixengineering.forge.FileWriter", qos: .userInitiated)
    package init() {}

    private func perform<Value: Sendable>(
        on queue: DispatchQueue, _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let cancelled = Mutex(false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                queue.async {
                    next.resume(with: Result {
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        return try work()
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    package func resolve(_ path: URL) async throws -> FileLocation {
        try await perform(on: reader) {
            guard path.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let url = path.standardizedFileURL.resolvingSymlinksInPath()
            let stamp = try FileStamp(url)
            guard stamp.regular || stamp.directory else { throw DocumentIOError.notRegular }
            return FileLocation(url: url, isDirectory: stamp.directory)
        }
    }

    package func create(_ url: URL) async throws {
        try await perform(on: writer) { try Data().write(to: url, options: .withoutOverwriting) }
    }

    package func load(_ url: URL, initialTextLimit: Int? = nil) async throws -> LoadedFile {
        try await perform(on: reader) { try LoadedFile.read(url, initialTextLimit: initialTextLimit) }
    }

    package func save(_ snapshot: DocumentSnapshot, to url: URL, expecting stamp: FileStamp,
                      hasBOM: Bool) async throws -> FileStamp {
        try await perform(on: writer) {
            let data = try snapshot.data()
            let files = FileManager.default
            let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                          appropriateFor: url, create: true)
            defer { try? files.removeItem(at: directory) }
            let staged = directory.appendingPathComponent("saving")
            try (hasBOM ? LoadedFile.marker : Data()).write(to: staged, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: staged)
            do {
                try output.seekToEnd()
                try output.write(contentsOf: data)
                try output.close()
            } catch { try? output.close(); throw error }
            try files.setAttributes([.posixPermissions: NSNumber(value: stamp.mode & 0o777)],
                                    ofItemAtPath: staged.path)
            var coordinationError: NSError?
            var result: Result<FileStamp, Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { file in
                result = Result {
                    guard stamp.regular, try FileStamp(file) == stamp else { throw DocumentIOError.changed }
                    _ = try files.replaceItemAt(file, withItemAt: staged)
                    return try FileStamp(file)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return try result.get()
        }
    }
}
