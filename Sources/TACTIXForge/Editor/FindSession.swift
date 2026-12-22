import Foundation
import TACTIXForgeEngine
import Observation

@MainActor @Observable final class FindSession {
    static let limit = 4096
    var query = ""
    var replacement = ""
    var replacing = false
    var focusID = 0
    private(set) var results = [NSRange]()
    private(set) var searching = false
    private(set) var error: String?
    private var version: UInt64 = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    var complete: Bool { results.count <= Self.limit && !searching && error == nil }
    var hasResults: Bool { !results.isEmpty && complete }

    func close(_ tab: EditorTab) {
        worker?.cancel()
        tab.find = nil
        tab.view?.needsDisplay = true
        tab.focus()
    }

    func refresh(for tab: EditorTab, navigate: Bool = true) {
        worker?.cancel()
        results = []
        tab.view?.needsDisplay = true
        error = nil
        searching = !query.isEmpty
        guard searching else { return }
        let text = tab.doc.buffer, key = query, revision = tab.doc.revision, limit = Self.limit
        worker = Task { [weak self, weak tab] in
            do {
                try await Task.sleep(for: .milliseconds(90))
                let ranges = try await Self.lookup(text, key: key, limit: limit + 1)
                guard let self, let tab, !Task.isCancelled, tab.doc.revision == revision, self.query == key else { return }
                self.version = revision
                self.searching = false
                if ranges.count > limit {
                    self.error = "More than \(limit) matches. Refine the search."
                    return
                }
                self.results = ranges
                tab.view?.needsDisplay = true
                if navigate { self.move(tab, initial: true) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = error.localizedDescription
                self?.searching = false
            }
        }
    }

    static func lookup(_ buffer: RustBuffer, key: String, limit: Int) async throws -> [NSRange] {
        let task = Task.detached(priority: .userInitiated) { try buffer.occurrences(of: key, limit: limit) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func move(_ tab: EditorTab, backward: Bool = false, initial: Bool = false) {
        guard hasResults, version == tab.doc.revision else { return }
        let position = tab.selection.range.location
        let index = backward ? results.lastIndex { $0.location < position } ?? (results.count - 1)
            : results.firstIndex { initial ? $0.location >= position : $0.location > position } ?? 0
        tab.selection = TextSelection(results[index])
        tab.dismissSuggestions()
        tab.revealRequest &+= 1
    }

    func replace(_ tab: EditorTab, all: Bool) {
        guard hasResults, version == tab.doc.revision else { return }
        let ranges = all ? results : results.filter { $0 == tab.selection.range }
        guard !ranges.isEmpty else { move(tab, initial: true); return }
        let actions = ranges.map { BufferEdit(range: $0, text: replacement) }
        let pos = tab.selection.range.location
        if !tab.doc.editBatch(actions, source: tab, after: { [.caret($0.transform(pos))] }) {
            error = "The document could not be changed."
        } else if !all { refresh(for: tab) }
    }
}

extension EditorTab {
    func presentFind(replace: Bool) {
        let session = find ?? FindSession()
        find = session
        session.replacing = replace
        let range = selection.range
        if range.length > 0 && range.length < 512 {
            let sample = doc.buffer.text(range)
            if !sample.contains(where: \.isNewline) { session.query = sample }
        }
        session.focusID &+= 1
        session.refresh(for: self)
    }

    func selectOccurrences(all: Bool) {
        view?.unmarkText()
        dismissSuggestions()
        editorNotice = nil
        if selection.range.length == 0 {
            guard let view, let word = view.word(at: selection.head), word.length > 0 else { return }
            selection = TextSelection(word)
            if !all { return }
        }
        let range = selection.range, token = doc.buffer.text(range), text = doc.buffer
        let revision = doc.revision, limit = FindSession.limit
        occurrenceTask?.cancel()
        occurrenceTask = Task { [weak self] in
            do {
                let ranges = try await FindSession.lookup(text, key: token, limit: limit + 1)
                guard !Task.isCancelled, let self, self.doc.revision == revision else { return }
                guard ranges.count <= limit else { self.editorNotice = "More than \(limit) matches"; return }
                let chosen = Set(self.selections.map(\.range))
                if all {
                    guard !ranges.isEmpty else { return }
                    let first = ranges.first { $0.location >= range.location } ?? ranges[0]
                    self.selections = [TextSelection(first)] + ranges.filter { $0 != first }.map(TextSelection.init)
                } else {
                    let options = ranges.filter { !chosen.contains($0) }
                    guard let next = options.first(where: { $0.location >= NSMaxRange(range) }) ?? options.first
                    else { return }
                    self.selections = [TextSelection(next)] + self.selections
                }
                self.folds = FoldMap()
                self.revealRequest &+= 1
            } catch { if !Task.isCancelled { self?.editorNotice = error.localizedDescription } }
        }
    }
}
