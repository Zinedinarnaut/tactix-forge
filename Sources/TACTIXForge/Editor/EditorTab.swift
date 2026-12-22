import AppKit
import Observation
import TACTIXForgeEngine

@MainActor @Observable final class EditorTab: Identifiable {
    let id = UUID()
    let doc: Document
    var isPinned = false
    var selections: [TextSelection] {
        get { storedSelections }
        set {
            storedSelections = TextSelection.normalized(newValue)
            occurrenceTask?.cancel()
            occurrenceTask = nil
        }
    }
    private var storedSelections = [TextSelection()]
    var selection: TextSelection {
        get { storedSelections[0] }
        set { selections = [newValue] }
    }
    var folds = FoldMap()
    var find: FindSession?
    var editorNotice: String?
    @ObservationIgnored var occurrenceTask: Task<Void, Never>?
    @ObservationIgnored weak var view: CodeView?
    var firstVisibleLine = 0
    var visibleLineCount = 1
    var mode: MotionMode = .insert
    var scroll = CGPoint.zero
    var focusRequest = 0
    var revealRequest = 0
    var suggestions: [LSPCompletion] = []
    var highlighted = 0
    var popupPoint = CGPoint.zero
    var completionStart = 0
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var completionTask: Task<Void, Never>?

    init(_ doc: Document) {
        self.doc = doc
        doc.tabs.add(self)
    }

    var line: Int { doc.buffer.line(selection.head) }
    var column: Int { selection.head - doc.buffer.start(line) }

    func focus() { focusRequest &+= 1 }

    func setCursor(_ position: Int, extending: Bool = false) {
        selection = TextSelection(anchor: extending ? selection.anchor : position, head: position)
        revealRequest &+= 1
    }

    func jump(line: Int, column: Int, length: Int = 0) {
        let b = doc.buffer
        let start = max(0, column)
        let end = start + min(max(0, length), Int.max - start)
        selection = TextSelection(anchor: b.offset(line: line, column: start),
                                  head: b.offset(line: line, column: end))
        revealRequest &+= 1
        focus()
    }

    func dismissSuggestions() {
        request &+= 1
        completionTask?.cancel()
        if !suggestions.isEmpty { suggestions.removeAll() }
    }

    func suggest(automatic: Bool = false) {
        dismissSuggestions()
        guard selections.count == 1, let service = doc.language else { return }
        let key = request, pos = selection.head, row = line, col = column
        let before = doc.buffer.text(NSRange(location: pos - min(col, 512), length: min(col, 512)))
        let prefix = String(before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
        completionStart = pos - prefix.utf16.count
        completionTask = Task { [weak self] in
            if automatic { try? await Task.sleep(for: .milliseconds(145)) }
            guard !Task.isCancelled, let self else { return }
            service.complete(doc.url, line: row, column: col) { [weak self] items in
                guard let self, self.request == key, self.selection.head == pos else { return }
                self.highlighted = 0
                self.suggestions = Array(items.lazy.filter {
                    prefix.isEmpty || $0.label.localizedCaseInsensitiveContains(prefix)
                }.prefix(60))
            }
        }
    }

    func acceptSuggestion(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        let item = suggestions[index]
        let b = doc.buffer
        var range = NSRange(location: completionStart, length: max(0, selection.head - completionStart))
        if let edit = item.edit {
            let a = b.offset(line: edit.line, column: edit.column)
            let z = b.offset(line: edit.endLine, column: edit.endColumn)
            range = NSRange(location: a, length: max(0, z - a))
        }
        doc.edit(range, text: item.insertText, source: self)
        focus()
    }
}
