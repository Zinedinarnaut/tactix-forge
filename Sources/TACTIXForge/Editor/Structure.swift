import Foundation
import TACTIXForgeEngine

struct SourceSymbol: Identifiable, Sendable {
    let first, last: Int
    let title: String
    let icon: String
    var id: Int { first }
}

struct SourceOutline: Sendable {
    var revision: UInt64 = 0
    var blocks = [Int: Int]()
    var symbols = [SourceSymbol]()

    func enclosing(_ line: Int) -> SourceSymbol? {
        symbols.last { $0.first <= line && $0.last >= line }
    }

    static func build(_ buffer: RustBuffer, revision: UInt64) throws -> Self {
        var result = Self(revision: revision)
        let items = try buffer.outline()
        for item in items {
            try Task.checkCancellation()
            if item.kind == .fold {
                result.blocks[item.first] = max(result.blocks[item.first] ?? 0, item.last)
            } else if result.symbols.last?.first != item.first {
                let start = buffer.start(item.first)
                let end = buffer.offset(line: item.first, column: 120)
                guard end >= start else { throw CancellationError() }
                let label = try buffer.read(NSRange(location: start, length: end - start))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let icon = item.kind == .type ? "cube" : item.kind == .function ? "function" : "number"
                result.symbols.append(SourceSymbol(first: item.first, last: item.last, title: label, icon: icon))
            }
        }
        return result
    }
}

extension Document {
    /// Wait for the parser without holding the rope lock. A newer edit
    /// supersedes this work, including a traversal already in progress.
    func requestOutline() {
        guard ["swift","rs"].contains(url.pathExtension.lowercased()) else { return }
        outlineTask?.cancel()
        let version = revision, text = buffer
        outlineTask = Task { [weak self] in
            do {
                if version > 1 { try await Task.sleep(for: .milliseconds(160)) }
                while text.parsed != version {
                    guard text.revision == version else { return }
                    try await Task.sleep(for: .milliseconds(24))
                }
                let worker = Task.detached(priority: .utility) {
                    try SourceOutline.build(text, revision: version)
                }
                let result = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                guard !Task.isCancelled, let self, self.revision == version else { return }
                self.outline = result
            } catch { return }
        }
    }

    var currentOutline: SourceOutline {
        outline.revision == revision ? outline : SourceOutline()
    }
}

/// Hidden lines are the interiors of disjoint blocks. Keep the closing
/// delimiter visible so an "else" or trailing code is never hidden with it.
struct FoldMap: Equatable {
    private(set) var hidden = [Range<Int>]()
    init() {}

    /// Preserve folds wholly outside the edit. A change in either delimiter
    /// or in the hidden body exposes that block immediately in both panes.
    func anchors(in buffer: RustBuffer, after changes: EditPositions) -> [Range<Int>] {
        var index = 0
        return hidden.compactMap { block in
            let start = buffer.start(block.lowerBound - 1), end = buffer.end(block.upperBound)
            while index < changes.edits.count {
                let edit = changes.edits[index].range
                if edit.location > end { break }
                if NSMaxRange(edit) > start || edit.location == start { return nil }
                index += 1
            }
            return changes.transform(start)..<changes.transform(end)
        }
    }

    init(restoring anchors: [Range<Int>], in buffer: RustBuffer) {
        hidden = anchors.compactMap {
            let start = buffer.line($0.lowerBound) + 1, end = buffer.line($0.upperBound)
            return start < end ? start..<end : nil
        }
    }
    var isEmpty: Bool { hidden.isEmpty }
    var count: Int { hidden.reduce(0) { $0 + $1.count } }
    func collapsed(_ line: Int) -> Bool { hidden.contains { $0.lowerBound == line + 1 } }
    func contains(_ line: Int) -> Bool { hidden.contains { $0.contains(line) } }

    mutating func reveal(_ line: Int) { hidden.removeAll { $0.contains(line) } }
    mutating func toggle(first: Int, last: Int) {
        guard last > first + 1 else { return }
        if collapsed(first) { reveal(first + 1); return }
        let body = (first+1)..<last
        hidden.removeAll { $0.overlaps(body) }
        hidden.append(body)
        hidden.sort { $0.lowerBound < $1.lowerBound }
    }

    func logical(_ row: Int) -> Int {
        var result = row
        for range in hidden where result >= range.lowerBound { result += range.count }
        return result
    }

    func visual(_ line: Int) -> Int {
        var result = line
        for range in hidden where line >= range.lowerBound {
            result -= min(line + 1 - range.lowerBound, range.count)
        }
        return result
    }
}

extension EditorTab {
    func toggleFold(at row: Int? = nil) {
        let blocks = doc.currentOutline.blocks
        let target = row ?? line
        if folds.collapsed(target) {
            folds.reveal(target + 1)
            view?.needsDisplay = true
            focus()
            return
        }
        let first = blocks[target] != nil ? target : blocks.keys.filter { $0 < target && target < blocks[$0]! }.max()
        guard let first, let last = blocks[first] else { editorNotice = "No foldable block here"; return }
        let visible = folds.visual(first)
        folds.toggle(first: first, last: last)
        if folds.collapsed(first) && selections.contains(where: { folds.contains(doc.buffer.line($0.head)) }) {
            setCursor(doc.buffer.end(first))
        }
        if let view, first < firstVisibleLine {
            scroll.y = CGFloat(visible) * view.lineHeight
        }
        view?.needsDisplay = true
        focus()
    }

    func expandAll() {
        folds = FoldMap()
        revealRequest &+= 1
        focus()
    }
}
