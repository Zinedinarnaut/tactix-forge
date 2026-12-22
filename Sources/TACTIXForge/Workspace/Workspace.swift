import SwiftUI
import Observation
import TACTIXForgeEngine

enum Navigator: String, CaseIterable, Identifiable {
    case files = "Files", search = "Search", git = "Source Control", issues = "Issues"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .files: "folder"
        case .search: "magnifyingglass"
        case .git: "arrow.triangle.branch"
        case .issues: "exclamationmark.triangle"
        }
    }
}

@MainActor @Observable final class Pane: Identifiable {
    let id = UUID()
    var tabs: [EditorTab] = []
    var current: EditorTab?
    var intent = UUID()
    @ObservationIgnored var opening: Task<Void, Never>?

    func show(_ doc: Document) -> EditorTab {
        let tab: EditorTab
        if let existing = tabs.first(where: { $0.doc === doc }) {
            tab = existing
        } else {
            tab = EditorTab(doc)
            tabs.append(tab)
        }
        current = tab
        return tab
    }
}

@MainActor @Observable final class Workspace {
    private(set) var scope = ProjectScope([])
    var root: URL? { scope.folders.first?.url }
    var files = [String]()
    var tree = [FileNode]()
    var indexing = false
    private(set) var excludedFolders = Set<String>()
    var externalChanges = [URL: String]()
    var monitorUnavailable = false
    var filePrompt: NavigatorFilePrompt?
    @ObservationIgnored var tracking = ProjectTracking()
    var panes = [Pane()]
    var verticalSplit = false
    var focused = 0
    var pane: Pane { panes[focused] }
    var tab: EditorTab? { pane.current }
    var docs: [URL: Document] = [:]
    var navigator: Navigator = .files
    var visibility: NavigationSplitViewVisibility = .all
    var palette: PaletteMode? {
        didSet {
            if palette != nil { window?.makeFirstResponder(nil) }
        }
    }
    var terminal = TerminalSession()
    var showTerminal = false
    var git: GitState?
    var diff: DiffPreview?
    var search = ""
    var matches = [SearchHit]()
    var searching = false
    var searchFocus = 0
    var languageStatus = ""
    var message: String?
    var recent: [String]
    var dirty: Bool { docs.values.contains { $0.dirty || $0.saving } }
    var issues: Int { docs.values.reduce(0) { $0 + $1.diagnostics.count } }
    @ObservationIgnored var language: LanguageService?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var checkingGit = false
    @ObservationIgnored private var checkGitAgain = false
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    let io = DocumentIO()
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let servicesEnabled: Bool

    init(preferences: UserDefaults = .standard, servicesEnabled: Bool = true) {
        self.preferences = preferences
        self.servicesEnabled = servicesEnabled
        recent = preferences.stringArray(forKey: "recentProjects") ?? []
        WorkspaceRegistry.register(self)
    }
    @ObservationIgnored weak var window: NSWindow?

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Folder"
        panel.directoryURL = root
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = root
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func newFile(in folder: URL? = nil) {
        let panel = NSSavePanel()
        panel.directoryURL = folder ?? root
        panel.nameFieldStringValue = "Untitled.swift"
        panel.prompt = "Create"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let projectID = generation
        Task {
            do {
                let reservation = try WorkspaceRegistry.reserve(url)
                defer { WorkspaceRegistry.release(reservation) }
                try await io.create(url)
                guard projectID == generation else { return }
                open(url)
                refresh()
            } catch { message = error.localizedDescription }
        }
    }

    func confirmDiscard(_ documents: [Document]) -> Bool {
        if documents.contains(where: { $0.saving }) {
            message = "A file is still saving. Try again when the save finishes."
            return false
        }
        let dirty = documents.filter(\.dirty)
        if dirty.isEmpty { return true }
        let alert = NSAlert()
        alert.messageText = dirty.count == 1 ? "Discard changes to \(dirty[0].url.lastPathComponent)?" :
            "Discard changes to \(dirty.count) files?"
        alert.informativeText = "Cancel to return to your work and save your changes."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func shutdown() {
        WorkspaceRegistry.unregister(self)
        filePrompt = nil
        generation = UUID()
        checkingGit = false
        checkGitAgain = false
        tracking.stop()
        tracking = ProjectTracking()
        for item in panes { item.opening?.cancel() }
        terminal.stop()
        language?.shutdown()
        language = nil
        searchTask?.cancel()
    }

    func openFolder(_ folder: URL) {
        open(folder, directoryOnly: true)
    }

    private func selectFolder(_ url: URL) {
        if url == root { refresh(); return }
        guard confirmDiscard(Array(docs.values)) else { return }
        // The request choosing the initial folder can still be loading its file.
        pane.opening = nil
        shutdown()
        WorkspaceRegistry.register(self)
        focused = 0
        verticalSplit = false
        panes = [Pane()]
        docs = [:]
        externalChanges = [:]
        monitorUnavailable = false
        files = []
        tree = []
        search = ""
        matches = []
        searching = false
        showTerminal = false
        terminal = TerminalSession()
        git = nil
        languageStatus = ""
        scope = ProjectScope([url])
        excludedFolders = Set(preferences.stringArray(forKey: "TACTIXForge.Exclusions." + url.path) ?? [])
        let service = LanguageService(root: url), projectID = generation
        service.onStatus = { [weak self] status in
            guard self?.generation == projectID else { return }
            self?.languageStatus = status
        }
        service.onDiagnostics = { [weak self] path, diagnostics in
            guard self?.generation == projectID else { return }
            self?.docs[path.standardizedFileURL]?.diagnostics = diagnostics
        }
        language = servicesEnabled ? service : nil
        let saved = preferences.stringArray(forKey: "recentProjects") ?? []
        let updated: [String] = [url.path] + saved.filter { $0 != url.path }.prefix(7)
        preferences.set(updated, forKey: "recentProjects")
        for owner in WorkspaceRegistry.all where owner.preferences === preferences {
            owner.recent = updated
        }
        show(.files)
        tracking.start(in: self)
    }

    func refresh() {
        guard root != nil else { return }
        refreshGit()
        tracking.reconcile(Set(docs.keys))
        tracking.index()
    }

    func chooseAdditionalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add to Workspace"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await addFolder(url) }
            catch is CancellationError { return }
            catch { message = error.localizedDescription }
        }
    }

    func addFolder(_ folder: URL) async throws {
        let current = tracking
        let reservation = try WorkspaceRegistry.reserve(folder)
        defer { WorkspaceRegistry.release(reservation) }
        let file = try await io.resolve(folder)
        guard current === tracking else { throw CancellationError() }
        guard file.isDirectory else { throw DocumentIOError.notDirectory }
        guard root != nil else { selectFolder(file.url); return }
        let candidate = ProjectScope.Folder(url: file.url, prefix: "")
        guard !scope.folders.contains(where: { $0.contains(file.url) || candidate.contains($0.url) }) else {
            throw ProjectFolderError.overlap
        }
        changeFolders(scope.urls + [file.url])
    }

    func detachFolder(_ folder: URL) {
        guard folder != root, scope.urls.contains(folder) else { return }
        // Removing an index root leaves every open buffer and its history intact.
        changeFolders(scope.urls.filter { $0 != folder })
    }

    private func changeFolders(_ urls: [URL]) {
        searchTask?.cancel()
        tracking.stop()
        tracking = ProjectTracking()
        scope = ProjectScope(urls)
        excludedFolders = storedExclusions()
        tree = []
        files = []
        matches = []
        searching = !search.isEmpty
        palette = nil
        filePrompt = nil
        show(.files)
        tracking.start(in: self)
    }

    private func storedExclusions() -> Set<String> {
        Set(scope.folders.flatMap { folder in
            let paths = preferences.stringArray(forKey: "TACTIXForge.Exclusions." + folder.url.path) ?? []
            return paths.map { folder.prefix + $0 }
        })
    }

    func setExcluded(_ path: String, excluded: Bool) {
        guard let url = scope.url(for: path, directory: true),
              let folder = scope.folders.first(where: { $0.contains(url) && $0.url != url }),
              let relative = folder.relative(path) else { return }
        let key = "TACTIXForge.Exclusions." + folder.url.path
        var paths = Set(preferences.stringArray(forKey: key) ?? [])
        if excluded { paths.insert(relative) } else { paths.remove(relative) }
        preferences.set(paths.sorted(), forKey: key)
        for workspace in WorkspaceRegistry.all where workspace.scope.urls.contains(folder.url)
            && workspace.preferences === preferences {
            workspace.updateExclusions(workspace.storedExclusions())
        }
    }

    func folderMoved(from old: String, to new: String) {
        guard let folder = scope.folders.first(where: { old.hasPrefix($0.prefix) }) else { return }
        let paths = Set(excludedFolders.map { path in
            path == old || path.hasPrefix(old + "/") ? new + String(path.dropFirst(old.count)) : path
        })
        guard paths != excludedFolders else { return }
        preferences.set(paths.compactMap(folder.relative).sorted(), forKey: "TACTIXForge.Exclusions." + folder.url.path)
        updateExclusions(paths)
    }

    private func updateExclusions(_ paths: Set<String>) {
        excludedFolders = paths
        searchTask?.cancel()
        matches = []
        searching = !search.isEmpty
        tracking.index()
    }

    func refreshGit() {
        guard servicesEnabled, let root else { return }
        // Imports and builds can produce many file events while Git is still
        // computing status. Keep one process and at most one pending refresh.
        if checkingGit { checkGitAgain = true; return }
        checkingGit = true
        let key = generation
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { try? GitState.load(root) }.value
            guard let self, key == self.generation else { return }
            self.checkingGit = false
            self.git = result
            if self.checkGitAgain {
                self.checkGitAgain = false
                self.refreshGit()
            }
        }
    }

    func gitAction(_ change: GitChange, staged: Bool, preview: Bool) {
        guard let git else { return }
        let key = generation
        Task {
            do {
                if preview {
                    let text = try await Task.detached { try git.diff(change, staged: staged) }.value
                    if key == generation { diff = DiffPreview(title: change.path, text: text) }
                } else {
                    try await Task.detached { try git.setStaged(staged, path: change.path) }.value
                    refreshGit()
                }
            } catch { message = error.localizedDescription }
        }
    }

    func show(_ section: Navigator) {
        visibility = .all
        navigator = section
        if section == .search { searchFocus &+= 1 }
        if section == .git { refreshGit() }
    }

    func find() {
        searchTask?.cancel()
        matches = []
        searching = false
        guard root != nil, !search.isEmpty else { return }
        searching = true
        let query = search, exclusions = excludedFolders, folders = scope
        searchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(200))
                let worker = Task.detached(priority: .userInitiated) {
                    try folders.search(query, excluding: exclusions)
                }
                let hits = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                matches = hits
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if !Task.isCancelled { searching = false }
        }
    }

    func activate(_ target: Pane, _ tab: EditorTab, focus: Bool = true) {
        guard let idx = panes.firstIndex(where: { $0 === target }) else { return }
        target.intent = UUID()
        focused = idx
        target.current = tab
        if focus { tab.focus() }
    }

    /// A new open supersedes earlier pending reads in the same pane.
    @discardableResult
    func open(_ path: URL, line: Int? = nil, column: Int = 0, length: Int = 0,
              directoryOnly: Bool = false) -> Task<Void, Never> {
        let initial = pane, project = generation, key = UUID()
        initial.opening?.cancel()
        initial.intent = key
        let task = Task { [weak self, weak initial] in
            guard let self, let initial else { return }
            var target = initial
            var projectID = project
            defer { if initial.intent == key { initial.opening = nil } }
            @MainActor func current() -> Bool {
                !Task.isCancelled && projectID == self.generation && target.intent == key
                    && self.panes.contains(where: { $0 === target })
            }
            do {
                let reservation = try WorkspaceRegistry.reserve(path)
                defer { WorkspaceRegistry.release(reservation) }
                let file = try await self.io.resolve(path)
                guard current() else { return }
                let resolved = try WorkspaceRegistry.reserve(file.url)
                defer { WorkspaceRegistry.release(resolved) }
                if file.isDirectory { self.selectFolder(file.url); return }
                guard !directoryOnly else { throw DocumentIOError.notDirectory }
                let url = file.url
                if self.root == nil {
                    self.selectFolder(url.deletingLastPathComponent())
                    target = self.pane
                    target.intent = key
                    projectID = self.generation
                }
                if self.docs[url] == nil {
                    let needsText = self.language != nil && ServerKind(url) != nil
                    let loaded = try await self.io.load(url, initialTextLimit: needsText ? 4 * 1024 * 1024 : nil)
                    guard current() else { return }
                    // A different pane may have opened it during the read.
                    if self.docs[url] == nil {
                        self.docs[url] = Document(url, file: loaded, language: self.language)
                    }
                }
                guard let doc = self.docs[url] else { return }
                let tab = target.show(doc)
                self.activate(target, tab)
                if let line { tab.jump(line: line, column: column, length: length) }
            } catch {
                if current() { self.message = "\(path.lastPathComponent)\n\(error.localizedDescription)" }
            }
        }
        initial.opening = task
        return task
    }

    func save() {
        guard let doc = tab?.doc, !doc.saving, doc.dirty else { return }
        let snapshot: DocumentSnapshot
        do { snapshot = try doc.buffer.snapshot() }
        catch { message = error.localizedDescription; return }
        let state = doc.state, stamp = doc.stamp, url = doc.url
        doc.saving = true
        Task {
            defer {
                doc.saving = false
                if docs[url] === doc { tracking.reconcile([url]) }
            }
            do {
                doc.stamp = try await io.save(snapshot, to: url, expecting: stamp, hasBOM: doc.hasBOM)
                doc.savedState = state
                externalChanges[url] = nil
                if doc.state == state { doc.language?.save(url) }
                refreshGit()
                if !search.isEmpty { find() }
            } catch { message = error.localizedDescription }
        }
    }

    func split() { split(stacked: false) }
    func splitBelow() { split(stacked: true) }

    private func split(stacked: Bool) {
        if panes.count == 2 {
            if verticalSplit != stacked {
                verticalSplit = stacked
                tab?.focus()
                return
            }
            let keep = pane
            let removed = panes[1 - focused]
            removed.opening?.cancel()
            for tab in removed.tabs where !keep.tabs.contains(where: { $0.doc === tab.doc }) {
                keep.tabs.append(tab)
            }
            focused = 0
            panes = [keep]
            verticalSplit = false
            keep.current?.focus()
        } else if let current = tab {
            verticalSplit = stacked
            let other = Pane()
            let copy = other.show(current.doc)
            copy.selections = current.selections
            copy.isPinned = current.isPinned
            copy.scroll = current.scroll
            panes.append(other)
            activate(other, copy)
        }
    }

    func close(_ tab: EditorTab, in target: Pane) {
        guard let i = target.tabs.firstIndex(where: { $0 === tab }) else { return }
        let doc = tab.doc
        if !panes.flatMap(\.tabs).contains(where: { $0 !== tab && $0.doc === doc }) {
            guard confirmDiscard([doc]) else { return }
            language?.close(doc.url)
            docs[doc.url] = nil
            externalChanges[doc.url] = nil
        }
        target.tabs.remove(at: i)
        if target.current === tab {
            target.current = target.tabs.isEmpty ? nil : target.tabs[min(i, target.tabs.count - 1)]
        }
        if target.tabs.isEmpty && panes.count > 1 {
            target.opening?.cancel()
            focused = 0
            panes.removeAll(where: { $0 === target })
            verticalSplit = false
        }
        pane.current?.focus()
    }
}

struct FileNode: Identifiable, Sendable {
    let id: String
    let name: String
    let children: [Self]?

    static func build(_ paths: [String], prefix: String = "") -> [FileNode] {
        guard !Task.isCancelled else { return [] }
        let groups = Dictionary(grouping: paths) { $0.prefix { $0 != "/" } }
        return groups.map { name, values in
            let id = prefix + name
            let nested = values[0].contains("/") ? build(values.compactMap { path -> String? in
                let rest = path.dropFirst(name.count + 1)
                return rest.isEmpty ? nil : String(rest)
            }, prefix: id + "/") : nil
            return FileNode(id: id, name: String(name), children: nested)
        }.sorted {
            if ($0.children == nil) != ($1.children == nil) { return $0.children != nil }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
