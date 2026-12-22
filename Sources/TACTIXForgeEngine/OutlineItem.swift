import Foundation
internal import IdeCore

/// Zero-based, inclusive line spans from an immutable Tree-sitter tree.
package struct OutlineItem: Sendable, Equatable {
    package enum Kind: UInt32, Sendable { case fold, type, function, declaration }
    package let first, last: Int
    package let kind: Kind

    private final class Items { var value = [OutlineItem]() }

    static func read(_ snapshot: OpaquePointer) throws -> [OutlineItem] {
        let result = Items()
        let ok = ide_outline_visit(snapshot, Unmanaged.passUnretained(result).toOpaque()) { context, first, last, kind in
            guard let context, let kind = Kind(rawValue: kind), !Task.isCancelled else { return false }
            let items = Unmanaged<Items>.fromOpaque(context).takeUnretainedValue()
            items.value.append(OutlineItem(first: first, last: last, kind: kind))
            return items.value.count < 16_384
        }
        guard ok else { throw EngineError.last() }
        try Task.checkCancellation()
        return result.value
    }
}
