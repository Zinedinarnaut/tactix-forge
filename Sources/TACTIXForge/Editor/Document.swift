import AppKit
import Observation
import TACTIXForgeEngine

/// A file is shared by both panes. Only cursor and scroll state are per tab.
@MainActor @Observable final class Document {
    let url: URL
    let buffer: RustBuffer
    let newline: String
    let hasBOM: Bool
    let undo = UndoManager()
    var stamp: FileStamp
    var diagnostics: [LSPDiagnostic] = []
    var outline = SourceOutline()
    @ObservationIgnored var outlineTask: Task<Void, Never>?
    var revision: UInt64
    var saving = false
    var state: UUID
    var savedState: UUID
    var dirty: Bool { state != savedState }
    @ObservationIgnored weak var language: LanguageService?
    @ObservationIgnored let tabs = NSHashTable<EditorTab>.weakObjects()

    init(_ url: URL, file: LoadedFile, language: LanguageService?) {
        self.url = url
        buffer = file.buffer
        newline = file.newline
        hasBOM = file.hasBOM
        stamp = file.stamp
        revision = file.buffer.revision
        let initial = UUID()
        state = initial
        savedState = initial
        undo.levelsOfUndo = 300
        if let text = file.initialText {
            self.language = language
            language?.open(url, text: text)
        }
        requestOutline()
    }

    deinit { outlineTask?.cancel() }

    @discardableResult
    func edit(_ range: NSRange, text: String, source: EditorTab?) -> Bool {
        editBatch([BufferEdit(range: range, text: text)], source: source,
                  after: { [.caret(NSMaxRange($0.inverse[0].range))] })
    }

    /// Edits use the original document's coordinates. The Rust commit is
    /// all-or-nothing. Only a successful commit publishes history and LSP edits.
    @discardableResult
    func editBatch(_ edits: [BufferEdit], source: EditorTab?, restore: UUID? = nil,
                   after: ((EditPositions) -> [TextSelection])? = nil) -> Bool {
        let size = buffer.length
        if edits.count > 1, restore == nil {
            var available = 32 * 1024 * 1024
            for edit in edits {
                available -= edit.text.utf8.count
                guard available >= 0 else {
                    source?.editorNotice = "Multiple edits can insert up to 32 MiB at once"
                    return false
                }
            }
        }
        var positions = EditPositions()
        var changes = [(LSPRange, String)]()
        var previousEnd = 0
        for edit in edits {
            let range = edit.range
            guard !edit.text.utf8.contains(0), range.location >= previousEnd, range.location <= size,
                  range.length >= 0, range.length <= size - range.location,
                  let oldText = try? buffer.read(range) else { return false }
            previousEnd = NSMaxRange(range)
            if range.length == 0 && edit.text.isEmpty { continue }
            positions.append(edit, previous: oldText)
            if language != nil {
                let first = buffer.line(range.location), last = buffer.line(previousEnd)
                let r = LSPRange(line: first, column: range.location - buffer.start(first),
                                 endLine: last, endColumn: previousEnd - buffer.start(last))
                changes.append((r, edit.text))
            }
        }
        guard let first = positions.edits.first else { return true }
        let observers = tabs.allObjects
        let anchors = observers.map { $0.folds.anchors(in: buffer, after: positions) }
        do {
            if positions.edits.count == 1 { try buffer.replace(first.range, with: first.text) }
            else { try buffer.replace(positions.edits) }
        } catch { return false }

        let original = state, oldSelections = source?.selections, inverse = positions.inverse
        undo.registerUndo(withTarget: self) { [weak source] doc in
            doc.editBatch(inverse, source: source, restore: original, after: { _ in oldSelections ?? [] })
        }
        revision = buffer.revision
        state = restore ?? UUID()
        for (tab, saved) in zip(observers, anchors) {
            tab.dismissSuggestions()
            tab.editorNotice = nil
            if !tab.folds.isEmpty { tab.folds = FoldMap(restoring: saved, in: buffer) }
            if tab === source, let after {
                tab.selections = after(positions)
            } else {
                tab.selections = tab.selections.map(positions.transform)
            }
            if tab === source { tab.revealRequest &+= 1 }
            tab.find?.refresh(for: tab, navigate: false)
        }
        if !changes.isEmpty { language?.change(url, changes: Array(changes.reversed())) }
        requestOutline()
        return true
    }
}
