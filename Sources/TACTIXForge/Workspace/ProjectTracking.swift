import AppKit
import TACTIXForgeEngine

/// One lifetime per set of roots. The watcher starts before the first walk, so an
/// event arriving during an index refresh can request exactly one follow-up.
@MainActor final class ProjectTracking {
    private weak var workspace: Workspace?
    private var monitors = [ProjectMonitor]()
    private var pending = ProjectEvents()
    private var debounce: Task<Void, Never>?
    private var walk: Task<Void, Never>?
    private var indexAgain = false
    private var directories = [String]()
    private var pendingDocuments = Set<URL>()
    private var reconciliation: Task<Void, Never>?

    func start(in workspace: Workspace) {
        let folders = workspace.scope.folders
        self.workspace = workspace
        workspace.indexing = true
        let callback: @Sendable (ProjectEvents) -> Void = { [weak self] changes in
            Task { @MainActor in self?.enqueue(changes) }
        }
        Task { [weak self] in
            let watchers = await Task.detached(priority: .utility) {
                folders.compactMap { folder in
                    ProjectMonitor(root: folder.url) { events in
                        var update = events
                        if !folder.prefix.isEmpty {
                            update.paths = Set(events.paths.map { folder.prefix + $0 })
                        }
                        callback(update)
                    }
                }
            }.value
            guard let self, let owner = self.workspace else { return }
            self.monitors = watchers
            owner.monitorUnavailable = watchers.count != folders.count
            owner.refresh()
        }
    }

    func stop() {
        workspace = nil
        debounce?.cancel()
        reconciliation?.cancel()
        walk?.cancel()
        monitors.removeAll()
    }

    func index() {
        guard let workspace, workspace.root != nil else { return }
        walk?.cancel()
        indexAgain = false
        workspace.indexing = true
        let scope = workspace.scope, excluded = workspace.excludedFolders, previous = workspace.files, previousDirs = directories
        walk = Task { [weak self] in
            let worker = Task.detached(priority: .utility) { () throws -> ([String], [String], [FileNode])? in
                let entries = try scope.entries(excluding: excluded)
                let files = entries.filter { !$0.hasSuffix("/") }
                let directories = entries.filter { $0.hasSuffix("/") }
                guard files != previous || directories != previousDirs else { return nil }
                return (files, directories, FileNode.build(entries))
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, let owner = self.workspace else { return }
            self.walk = nil
            owner.indexing = false
            switch result {
            case .success(let update):
                if let (files, directories, tree) = update {
                    self.directories = directories
                    owner.files = files
                    owner.tree = tree
                }
                if !owner.search.isEmpty { owner.find() }
            case .failure(let error):
                owner.searching = false
                owner.message = error.localizedDescription
            }
            if self.indexAgain { self.index() }
        }
    }

    func enqueue(_ changes: ProjectEvents) {
        guard workspace != nil else { return }
        pending.merge(changes)
        // Bound the wait even when a generator writes files continuously.
        guard debounce == nil else { return }
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.debounce = nil
            let changes = self.pending
            self.pending = ProjectEvents()
            self.process(changes)
        }
    }

    private func process(_ events: ProjectEvents) {
        guard let workspace, workspace.root != nil else { return }
        let affected = Set(workspace.docs.keys.filter { url in
            if events.rescan { return true }
            guard let relative = workspace.scope.path(for: url) else { return false }
            return events.paths.contains(relative) || (events.structureChanged &&
                events.paths.contains { relative.hasPrefix($0 + "/") })
        })
        reconcile(affected)
        guard events.rescan || events.paths.contains(where: { path in
            !workspace.excludedFolders.contains { path == $0 || path.hasPrefix($0 + "/") }
        }) else { return }
        workspace.refreshGit()
        if events.structureChanged || events.rescan {
            if walk == nil { index() } else { indexAgain = true }
        } else if !workspace.search.isEmpty { workspace.find() }
    }

    func reconcile(_ urls: Set<URL>) {
        guard workspace != nil, !urls.isEmpty else { return }
        pendingDocuments.formUnion(urls)
        guard reconciliation == nil else { return }
        reconciliation = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, let url = self.pendingDocuments.popFirst() {
                await self.check(url)
            }
            self.reconciliation = nil
        }
    }

    private func check(_ url: URL) async {
        guard let owner = workspace, let doc = owner.docs[url], !doc.saving else { return }
        let stamp = doc.stamp
        @MainActor func current() -> Bool {
            !Task.isCancelled && owner.docs[url] === doc && !doc.saving && doc.stamp == stamp
        }
        do {
            let disk = try await Task.detached(priority: .utility) { try FileStamp(url) }.value
            guard current() else { return }
            guard disk != stamp else { owner.externalChanges[url] = nil; return }
            guard !doc.dirty else { throw DocumentIOError.changed }
            let state = doc.state
            let needsText = owner.language != nil && ServerKind(url) != nil
            let file = try await owner.io.load(url, initialTextLimit: needsText ? 4 * 1024 * 1024 : nil)
            guard current() else { return }
            guard !doc.dirty, doc.state == state else { throw DocumentIOError.changed }
            owner.externalChanges[url] = nil
            owner.language?.close(url)
            let fresh = Document(url, file: file, language: owner.language)
            owner.docs[url] = fresh
            for pane in owner.panes {
                for (index, tab) in pane.tabs.enumerated() where tab.doc === doc {
                    let replacement = EditorTab(fresh)
                    @MainActor func position(_ old: Int) -> Int {
                        let row = doc.buffer.line(old)
                        guard row < fresh.buffer.count else { return fresh.buffer.length }
                        return fresh.buffer.offset(line: row, column: old - doc.buffer.start(row))
                    }
                    replacement.selections = tab.selections.map {
                        TextSelection(anchor: position($0.anchor), head: position($0.head))
                    }
                    replacement.scroll = tab.scroll
                    replacement.isPinned = tab.isPinned
                    if (owner.window?.firstResponder as? CodeView)?.tab === tab { replacement.focus() }
                    pane.tabs[index] = replacement
                    if pane.current === tab { pane.current = replacement }
                }
            }
        } catch {
            guard current() else { return }
            owner.externalChanges[url] = doc.dirty
                ? "File changed on disk. Your edits are still here. Copy them before reopening."
                : "Could not reload this file. Your open copy is unchanged. " + error.localizedDescription
        }
    }
}
