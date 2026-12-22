import SwiftUI

struct NavigatorView: View {
    @Bindable var workspace: Workspace
    let root: URL
    @FocusState private var searchFocus: Bool
    @State private var expanded = Set<String>()
    @State private var replacement = ""
    @State private var preparingReview = false
    @State private var review: ProjectReplacement?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Navigator", selection: $workspace.navigator) {
                ForEach(Navigator.allCases) { section in
                    Image(systemName: section.symbol).tag(section).help(section.rawValue).accessibilityLabel(section.rawValue)
                }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 9)
            HStack {
                Text(workspace.navigator == .files && workspace.scope.folders.count == 1 ? root.lastPathComponent : workspace.navigator.rawValue)
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if workspace.navigator == .files {
                    Button { workspace.newFile() } label: { Image(systemName: "doc.badge.plus") }.help("New File")
                    Button { workspace.filePrompt = NavigatorFilePrompt(folder: root) } label: {
                        Image(systemName: "folder.badge.plus")
                    }.help("New Folder")
                }
                if (workspace.navigator == .files || workspace.navigator == .search) && !workspace.excludedFolders.isEmpty {
                    Menu {
                        Section("Include Folder Again") {
                            ForEach(workspace.excludedFolders.sorted(), id: \.self) { path in
                                Button(path) { workspace.setExcluded(path, excluded: false) }
                            }
                        }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle.fill") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Excluded Folders").help("Manage Excluded Folders")
                }
                Button { workspace.refresh() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh Workspace")
            }.buttonStyle(.borderless).padding(.horizontal, 16).frame(height: 30)
            if let url = workspace.tab?.doc.url, let warning = workspace.externalChanges[url] {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            switch workspace.navigator {
            case .files: files
            case .search: search
            case .git: changes
            case .issues: diagnostics
            }
        }
        .sheet(item: $workspace.filePrompt) { prompt in
            NavigatorNameSheet(workspace: workspace, prompt: prompt)
        }
        .onChange(of: workspace.searchFocus) { searchFocus = true }
        .onChange(of: workspace.navigator) {
            if workspace.navigator == .search { searchFocus = true }
            if workspace.navigator == .git { workspace.refreshGit() }
        }
        .onChange(of: workspace.scope, initial: true) { _, scope in
            expanded = Set(scope.folders.compactMap { scope.path(for: $0.url) })
            replacement = ""
            review = nil
        }
        .onChange(of: workspace.tab?.doc.url, initial: true) { _, url in
            guard let url, let display = workspace.scope.path(for: url) else { return }
            let parts = display.split(separator: "/").dropLast()
            for index in parts.indices { expanded.insert(parts[...index].joined(separator: "/")) }
        }
    }

    private var files: some View {
        VStack(spacing: 0) {
            if workspace.indexing && workspace.tree.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if workspace.tree.isEmpty {
                hint("No indexed files", symbol: "folder")
            } else {
                List {
                    ForEach(workspace.tree) { node in
                        TreeRow(workspace: workspace, root: root, node: node, expanded: $expanded)
                    }
                }.listStyle(.sidebar)
            }
            Divider()
            HStack {
                Button { workspace.chooseFolder() } label: { Image(systemName: "folder") }
                    .help("Open Folder")
                Spacer()
                if workspace.monitorUnavailable {
                    Image(systemName: "exclamationmark.triangle")
                        .help("Live monitoring is unavailable. Use Refresh Workspace to check for changes.")
                }
                Text("\(workspace.files.count) files").font(.caption).foregroundStyle(.secondary)
            }.buttonStyle(.plain).padding(.horizontal, 16).frame(height: 34)
        }
    }

    private var search: some View {
        VStack(spacing: 0) {
            TextField("Search project", text: $workspace.search)
                .textFieldStyle(.roundedBorder).focused($searchFocus).padding(.horizontal, 12)
                .padding(.vertical, 8).onChange(of: workspace.search) { workspace.find() }
                .onAppear { searchFocus = true }
            HStack {
                TextField("Replace with", text: $replacement).textFieldStyle(.roundedBorder)
                    .help("Leave blank to remove the selected matches.")
                Button("Review…") {
                    preparingReview = true
                    let query = workspace.search, hits = workspace.matches, text = replacement, scope = workspace.scope
                    Task {
                        let plan = await ProjectReplacement.prepare(scope: scope, query: query, text: text, hits: hits)
                        preparingReview = false
                        if workspace.scope == scope && workspace.search == query && replacement == text {
                            review = plan
                        }
                    }
                }
                .disabled(preparingReview || workspace.searching || workspace.matches.isEmpty || replacement.utf8.contains(0))
                .help("Review project replacements before opening unsaved changes.")
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            .sheet(item: $review) { plan in ReplacementReview(workspace: workspace, plan: plan) }
            if workspace.searching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if workspace.matches.isEmpty {
                hint(workspace.search.isEmpty ? "Search file contents" : "No matches", symbol: "magnifyingglass")
            } else {
                List {
                    Section(workspace.matches.count == 500 ? "First 500 matches" : "\(workspace.matches.count) matches") {
                        ForEach(workspace.matches) { match in
                            Button {
                                if let file = workspace.scope.url(for: match.path) {
                                    workspace.open(file, line: match.line, column: match.column, length: match.length)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(match.path)  ·  \(match.line + 1)").font(.callout.weight(.medium))
                                        .truncationMode(.middle).lineLimit(1)
                                    Text(match.preview).font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary).lineLimit(2)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(match.path)
                        }
                    }
                }.listStyle(.sidebar)
            }
        }
    }

    @ViewBuilder private var changes: some View {
        if let git = workspace.git {
            if git.changes.isEmpty {
                hint("Working tree clean", symbol: "checkmark.circle")
            } else {
                List {
                    ForEach([false, true], id: \.self) { staged in
                        let rows = git.changes.filter { staged ? $0.staged : $0.unstaged }
                        if !rows.isEmpty {
                            Section(staged ? "Staged" : "Changes on Disk") {
                                ForEach(rows) { change in
                                    HStack {
                                        Button {
                                            workspace.open(git.root.appendingPathComponent(change.path))
                                        } label: {
                                            VStack(alignment: .leading) {
                                                Text(change.path).truncationMode(.middle).lineLimit(1)
                                                Text(change.label).font(.caption).foregroundStyle(.secondary)
                                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                        }.help(change.path)
                                        if change.code != "??" {
                                            Button {
                                                workspace.gitAction(change, staged: staged, preview: true)
                                            } label: { Image(systemName: "plus.forwardslash.minus") }.help("View Diff")
                                        }
                                        Button {
                                            workspace.gitAction(change, staged: !staged, preview: false)
                                        } label: { Image(systemName: staged ? "minus" : "plus") }
                                            .help(staged ? "Unstage" : "Stage File on Disk")
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }.listStyle(.sidebar)
            }
        } else { hint("No Git repository", symbol: "arrow.triangle.branch") }
    }

    @ViewBuilder private var diagnostics: some View {
        if workspace.issues == 0 {
            hint("No issues in open files", symbol: "checkmark.circle")
        } else {
            List {
                ForEach(workspace.docs.keys.sorted(by: { $0.path < $1.path }), id: \.self) { url in
                    if let doc = workspace.docs[url], !doc.diagnostics.isEmpty {
                        Section(url.lastPathComponent) {
                            ForEach(Array(doc.diagnostics.enumerated()), id: \.offset) { _, d in
                                Button {
                                    workspace.open(url, line: d.line, column: d.column,
                                                   length: d.line == d.endLine ? d.endColumn - d.column : 0)
                                } label: {
                                    HStack(alignment: .top) {
                                        Image(systemName: d.severity == 1 ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(d.severity == 1 ? Color.red : Color.orange)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(d.message).fixedSize(horizontal: false, vertical: true)
                                            Text("Line \(d.line + 1), column \(d.column + 1)")
                                                .foregroundStyle(.secondary).font(.caption)
                                        }
                                    }.padding(.vertical, 4)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }.listStyle(.sidebar)
        }
    }

    private func hint(_ text: String, symbol: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.title2)
            Text(text).font(.callout).multilineTextAlignment(.center)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct TreeRow: View {
    let workspace: Workspace, root: URL, node: FileNode
    @Binding var expanded: Set<String>
    var body: some View {
        if let url = workspace.scope.url(for: node.id, directory: node.children != nil) {
            row(url)
        }
    }
    private func row(_ url: URL) -> some View {
        Group {
            if let children = node.children {
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(node.id) }, set: { open in
                    if open { expanded.insert(node.id) } else { expanded.remove(node.id) }
                })) {
                    ForEach(children) { child in
                        TreeRow(workspace: workspace, root: root, node: child, expanded: $expanded)
                    }
                } label: {
                    Label(node.name, systemImage: expanded.contains(node.id) ? "folder.fill" : "folder")
                        .foregroundStyle(.primary).lineLimit(1)
                }
            } else {
                Button { workspace.open(url) } label: {
                    HStack(spacing: 6) {
                        FileGlyph(name: node.name)
                        Text(node.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let warning = workspace.externalChanges[url] {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(warning)
                        }
                        if workspace.docs[url]?.dirty == true { Circle().fill(.secondary).frame(width: 6, height: 6) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .listRowBackground(workspace.tab?.doc.url == url ? Color.accentColor.opacity(0.20) : .clear)
            }
        }
        .onDrag { NSItemProvider(object: url as NSURL) }
        .contextMenu {
            if node.children != nil {
                Button("New File…") { workspace.newFile(in: url) }
                Button("New Folder…") {
                    expanded.insert(node.id)
                    workspace.filePrompt = NavigatorFilePrompt(folder: url)
                }
                if !workspace.scope.urls.contains(url) {
                    Button("Exclude from Files and Search") { workspace.setExcluded(node.id, excluded: true) }
                }
            }
            if !workspace.scope.urls.contains(url) {
                Button("Rename…") { workspace.requestRename(url) }
            } else if url != root {
                Button("Remove Folder from Workspace") { workspace.detachFolder(url) }
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
    }
}

struct DiffSheet: View {
    let preview: DiffPreview
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(preview.title).lineLimit(1).font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
            Divider()
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(preview.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        Text(line).foregroundStyle(line.hasPrefix("+") ? Color.green :
                            line.hasPrefix("-") ? Color.red : line.hasPrefix("@@") ? .blue : .primary)
                    }
                }.font(.system(.body, design: .monospaced)).textSelection(.enabled).padding()
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.frame(width: 740, height: 475)
    }
}
