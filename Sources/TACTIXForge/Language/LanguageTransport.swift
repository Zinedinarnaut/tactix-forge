import Foundation

/// Read and write independently: a response larger than the pipe buffer must
/// still drain while an editor is sending a large didOpen notification.
final class LanguageTransport {
    private let process = Process()
    private let writer = DispatchQueue(label: "com.tactixengineering.forge.LanguageWriter", qos: .userInitiated)
    private var input: FileHandle?

    func start(_ kind: ServerKind, root: URL, queue: DispatchQueue,
               receive: @escaping (LSPObject?) -> Void) throws {
        var environment = ProcessInfo.processInfo.environment
        var paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        paths += [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cargo/bin").path,
                  "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = paths.joined(separator: ":")
        if kind == .swift {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sourcekit-lsp")
        } else {
            guard let path = paths.map({ $0 + "/rust-analyzer" }).first(where: FileManager.default.isExecutableFile)
            else { throw CocoaError(.fileNoSuchFile) }
            process.executableURL = URL(fileURLWithPath: path)
        }
        process.environment = environment
        process.currentDirectoryURL = root
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let handle = stdin.fileHandleForWriting
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        input = handle
        let output = stdout.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            var frames = LSPFrames()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            do {
                // FileHandle.read(upToCount:) can wait to fill its entire
                // buffer. A pipe must yield even a short initialize response.
                while true {
                    let count = Darwin.read(output.fileDescriptor, &buffer, buffer.count)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { break }
                    frames.append(Data(buffer.prefix(count)))
                    while let message = try frames.next() { queue.async { receive(message) } }
                }
            } catch {
                // Closed pipes and invalid LSP frames end this session.
            }
            queue.async { receive(nil) }
        }
    }

    func send(_ object: LSPObject) {
        guard let input else { return }
        writer.async {
            do {
                let data = try JSONSerialization.data(withJSONObject: object)
                try input.write(contentsOf: Data("Content-Length: \(data.count)\r\n\r\n".utf8))
                try input.write(contentsOf: data)
            } catch {
                try? input.close()
            }
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
        if let input { writer.async { try? input.close() } }
        input = nil
    }
}

/// Content-Length counts bytes, not Swift characters. Headers, UTF-8 scalars
/// and JSON bodies can each span arbitrary reads, or share a single read.
struct LSPFrames {
    private var storage = Data()
    private static let boundary = Data("\r\n\r\n".utf8)

    mutating func append(_ bytes: Data) { storage.append(bytes) }

    mutating func next() throws -> LSPObject? {
        guard let split = storage.range(of: Self.boundary) else {
            guard storage.count <= 8192 else { throw CocoaError(.fileReadCorruptFile) }
            return nil
        }
        let lines = String(decoding: storage[..<split.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        guard let length = lines.first(where: { $0.lowercased().hasPrefix("content-length:") }),
              let count = Int(length.dropFirst(15).trimmingCharacters(in: .whitespaces)),
              (1...64 * 1024 * 1024).contains(count) else { throw CocoaError(.fileReadCorruptFile) }
        let end = split.upperBound + count
        guard end <= storage.endIndex else { return nil }
        let payload = storage[split.upperBound..<end]
        storage.removeSubrange(..<end)
        guard let message = try JSONSerialization.jsonObject(with: payload) as? LSPObject
        else { throw CocoaError(.fileReadCorruptFile) }
        return message
    }
}
