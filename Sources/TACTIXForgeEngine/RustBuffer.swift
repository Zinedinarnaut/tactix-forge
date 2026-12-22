import Foundation
import Synchronization
internal import IdeCore

#if !arch(arm64) || !os(macOS)
#error("TACTIX Forge supports only Apple Silicon Macs.")
#endif

package enum EngineError: LocalizedError, Equatable {
    case incompatibleABI
    case invalidRange
    case invalidText
    case failure(UInt32)

    static func last() -> Self {
        switch ide_last_error() {
        case IDE_INVALID_RANGE: .invalidRange
        case IDE_INVALID_UTF8: .invalidText
        case let code: .failure(code)
        }
    }

    package var errorDescription: String? {
        switch self {
        case .incompatibleABI: "This version of TACTIX Forge is incompatible with the linked editor core."
        case .invalidRange: "The operation would split a character or exceed the document."
        case .invalidText: "TACTIX Forge can open UTF-8 text files only."
        case .failure(let code): "The editor core could not complete the operation (error \(code))."
        }
    }
}

package struct Highlight: Sendable {
    package let start, end: Int
    package let kind: UInt32
}

package struct BufferEdit: Sendable {
    package let range: NSRange
    package let text: String

    package init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }
}

/// An immutable capability. No caller can mutate or free the underlying rope.
package struct DocumentSnapshot: Sendable {
    fileprivate let buffer: RustBuffer
    package func data() throws -> Data { try buffer.export() }

    package func occurrences(of needle: String, limit: Int) throws -> [NSRange] {
        try buffer.findOccurrences(of: needle, limit: limit)
    }
}

/// Sole owner of one opaque handle. Never wait on I/O or an async operation
/// while holding the lock. All mutations after open belong to the UI actor.
package final class RustBuffer: Sendable {
    // C cannot express that constructors and snapshots return independent
    // allocations. The live document pointer never escapes its mutex.
    private struct Handle: @unchecked Sendable { let pointer: OpaquePointer }
    private let handle: Mutex<Handle>

    static func checkABI() throws {
        guard ide_abi_version() == IDE_CORE_ABI_VERSION else { throw EngineError.incompatibleABI }
    }

    package convenience init(url: URL, text: String) throws {
        try self.init(url: url, utf8: Data(text.utf8))
    }

    init(url: URL, utf8: Data) throws {
        try Self.checkABI()
        let raw = utf8.withUnsafeBytes { bytes in
            ide_new(url.path, bytes.bindMemory(to: CChar.self).baseAddress, bytes.count)
        }
        guard let raw else { throw EngineError.last() }
        handle = Mutex(Handle(pointer: raw))
    }

    private init(owning raw: OpaquePointer) { handle = Mutex(Handle(pointer: raw)) }
    private func locked<T: Sendable>(_ work: (OpaquePointer) throws -> T) rethrows -> T {
        try handle.withLock { try work($0.pointer) }
    }

    deinit { locked { ide_free($0) } }

    package var length: Int { locked { ide_length($0) } }
    package var count: Int { locked { ide_line_count($0) } }
    package var revision: UInt64 { locked { ide_revision($0) } }
    package var parsed: UInt64 { locked { ide_parsed_revision($0) } }

    package func snapshot() throws -> DocumentSnapshot {
        try locked { doc in
            guard let copy = ide_snapshot(doc) else { throw EngineError.last() }
            return DocumentSnapshot(buffer: RustBuffer(owning: copy))
        }
    }

    package func start(_ line: Int) -> Int { locked { ide_line_start($0, max(0, line)) } }
    package func line(_ offset: Int) -> Int { locked { ide_line_for_offset($0, max(0, offset)) } }

    private static func valid(_ range: NSRange) -> Bool {
        range.location >= 0 && range.length >= 0 && range.location != NSNotFound
            && range.length <= Int.max - range.location
    }

    /// Edits and undo must distinguish a failed read from legitimate empty text.
    package func read(_ range: NSRange) throws -> String {
        guard Self.valid(range) else { throw EngineError.invalidRange }
        return try locked { doc in
            var size = 0
            guard let ptr = ide_text(doc, range.location, NSMaxRange(range), &size) else { throw EngineError.last() }
            defer { ide_string_free(ptr) }
            return String(decoding: UnsafeRawBufferPointer(start: ptr, count: size), as: UTF8.self)
        }
    }

    package func text(_ range: NSRange? = nil) -> String {
        (try? read(range ?? NSRange(location: 0, length: length))) ?? ""
    }

    fileprivate func export() throws -> Data {
        try locked { doc in
            let end = ide_length(doc)
            guard ide_last_error() == IDE_OK else { throw EngineError.last() }
            var size = 0
            guard let ptr = ide_text(doc, 0, end, &size) else { throw EngineError.last() }
            return Data(bytesNoCopy: ptr, count: size, deallocator: .custom { bytes, _ in
                ide_string_free(bytes.assumingMemoryBound(to: CChar.self))
            })
        }
    }

    package func row(_ line: Int) -> String {
        guard line >= 0, line < count else { return "" }
        let a = start(line)
        var value = text(NSRange(location: a, length: start(line + 1) - a))
        if value.utf8.last == 10 { value.removeLast() }
        return value
    }

    package func end(_ line: Int) -> Int { locked { ide_line_end($0, max(0, line)) } }

    package func fixedWidthASCII(_ line: Int) -> Bool {
        line >= 0 && locked { ide_ascii_line($0, line) }
    }

    package func bracketPair(at offset: Int) -> [Int] {
        guard offset >= 0 else { return [] }
        return locked { doc in
            var pair = IdePair()
            guard ide_brackets(doc, offset, &pair) else { return [] }
            return [pair.opening, pair.closing]
        }
    }

    package func outline() throws -> [OutlineItem] {
        let snapshot = locked { ide_outline_snapshot($0).map { Handle(pointer: $0) } }
        guard let snapshot else { return [] }
        defer { ide_outline_free(snapshot.pointer) }
        return try OutlineItem.read(snapshot.pointer)
    }

    package func offset(line: Int, column: Int) -> Int {
        locked { ide_line_offset($0, max(0, line), max(0, column)) }
    }

    /// Sorted, non-overlapping ranges in the original document. Insertions at
    /// a shared offset retain their order. Rust commits a single revision.
    @MainActor package func replace(_ edits: [BufferEdit]) throws {
        guard !edits.isEmpty else { return }
        var descriptors = [IdeEdit]()
        descriptors.reserveCapacity(edits.count)
        var bytes = [UInt8]()
        for (i, edit) in edits.enumerated() {
            guard Self.valid(edit.range) else { throw EngineError.invalidRange }
            let offset: Int
            // Reuse repeated input (e.g. typing or pasting at many cursors).
            // String equality would conflate distinct Unicode spellings.
            if let previous = descriptors.last, edit.text.utf8.elementsEqual(edits[i - 1].text.utf8) {
                offset = previous.offset
            } else {
                offset = bytes.count
                bytes.append(contentsOf: edit.text.utf8)
            }
            descriptors.append(IdeEdit(start: edit.range.location, end: NSMaxRange(edit.range),
                                       offset: offset, bytes: edit.text.utf8.count))
        }
        try descriptors.withUnsafeBufferPointer { ranges in
            try bytes.withUnsafeBufferPointer { payload in
                try locked { doc in
                    guard ide_replace_many(doc, ranges.baseAddress, ranges.count, payload.baseAddress, payload.count)
                    else { throw EngineError.last() }
                }
            }
        }
    }

    /// Scan a private snapshot so edits can continue while this task runs.
    package func occurrences(of needle: String, limit: Int) throws -> [NSRange] {
        try Task.checkCancellation()
        return try snapshot().occurrences(of: needle, limit: limit)
    }

    fileprivate func findOccurrences(of needle: String, limit: Int) throws -> [NSRange] {
        try Task.checkCancellation()
        guard limit > 0, !needle.isEmpty else { return [] }
        let width = needle.utf16.count
        return try needle.withCString { string in
            try locked { doc in
                var count = 0
                let ptr = ide_occurrences(doc, string, needle.utf8.count, limit, { Task.isCancelled }, &count)
                if ptr == nil && ide_last_error() != IDE_OK { throw EngineError.last() }
                defer { ide_offsets_free(ptr, count) }
                try Task.checkCancellation()
                return UnsafeBufferPointer(start: ptr, count: count).map {
                    NSRange(location: $0, length: width)
                }
            }
        }
    }

    @MainActor package func replace(_ range: NSRange, with text: String) throws {
        guard Self.valid(range) else { throw EngineError.invalidRange }
        let bytes = text.utf8.count
        try text.withCString { string in
            try locked { doc in
                guard ide_replace(doc, range.location, NSMaxRange(range), string, bytes) else {
                    throw EngineError.last()
                }
            }
        }
    }

    package func highlights(_ start: Int, _ end: Int) -> [Highlight] {
        guard start >= 0, end > start else { return [] }
        return locked { doc in
            var count = 0
            guard let ptr = ide_highlights(doc, start, end, &count) else { return [] }
            defer { ide_spans_free(ptr, count) }
            return UnsafeBufferPointer(start: ptr, count: count).map {
                Highlight(start: $0.start, end: $0.end, kind: $0.kind)
            }
        }
    }
}
