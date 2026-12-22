import SwiftUI

struct EditorPaper: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        scheme == .dark ? Color(red: 28/255, green: 29/255, blue: 32/255) : Color.white
    }
}

struct FileGlyph: View {
    let name: String
    var kind: (String, Color) {
        switch (name as NSString).pathExtension.lowercased() {
        case "swift": ("swift", .orange)
        case "rs": ("gearshape.fill", .brown)
        case "md", "txt": ("doc.text", .cyan)
        case "json", "toml", "yml", "yaml", "plist": ("curlybraces", .purple)
        case "h", "cpp", "c", "m", "mm": ("chevron.left.forwardslash.chevron.right", .blue)
        case "sh", "zsh": ("terminal", .teal)
        case "jpeg", "png", "svg", "icns": ("photo", .green)
        default: ("doc", .secondary)
        }
    }
    var body: some View { Image(systemName: kind.0).foregroundStyle(kind.1).frame(width: 16) }
}

struct WorkspaceView: View {
    @Bindable var workspace: Workspace
    let keys: KeyMap
    @AppStorage("theme") var theme = "System"
    @Environment(\.scenePhase) private var phase

    @ViewBuilder private var editors: some View {
        if let root = workspace.root {
            ForEach(workspace.panes) { pane in
                EditorPane(workspace: workspace, pane: pane, root: root, keys: keys)
                    .frame(minWidth: 284, maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
            }
        }
    }

    var body: some View {
        Group {
            if let root = workspace.root {
                NavigationSplitView(columnVisibility: $workspace.visibility) {
                    NavigatorView(workspace: workspace, root: root)
                        .navigationSplitViewColumnWidth(min: 200, ideal: 255, max: 520)
                } detail: {
                    VStack(spacing: 0) {
                        VSplitView {
                            Group {
                                if workspace.verticalSplit && workspace.panes.count > 1 {
                                    VSplitView { editors }
                                } else {
                                    HSplitView { editors }
                                }
                            }.frame(minHeight: workspace.verticalSplit ? 320 : 180)
                            if workspace.showTerminal { TerminalPane(workspace: workspace, root: root) }
                        }
                        Divider()
                        StatusBar(workspace: workspace)
                    }
                    .modifier(ProjectIndentation(root: root))
                    .navigationTitle("\(root.lastPathComponent) — \(ProductIdentity.name)")
                    .toolbar {
                        ToolbarItem(placement: .navigation) {
                            Button("Quick Open", systemImage: "doc.text.magnifyingglass") { workspace.palette = .files }
                                .help("Quick Open  " + keys.key(.quick))
                        }
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button("Command Palette", systemImage: "command") { workspace.palette = .commands }
                                .help("Command Palette  " + keys.key(.palette))
                            Button("Split Editor", systemImage: workspace.panes.count > 1 ? "rectangle" : "rectangle.split.2x1") {
                                if workspace.verticalSplit { workspace.splitBelow() } else { workspace.split() }
                            }.contextMenu {
                                Button("Split Right") { workspace.split() }
                                Button("Split Below") { workspace.splitBelow() }
                            }.disabled(workspace.tab == nil).help("Toggle Split  " + keys.key(.split))
                            Button("Terminal", systemImage: workspace.showTerminal ? "terminal.fill" : "terminal") {
                                Action.terminal.run(workspace)
                            }.help("Toggle Terminal  " + keys.key(.terminal))
                        }
                    }
                }
            } else {
                WelcomeView(workspace: workspace, keys: keys)
            }
        }
        .frame(minWidth: 840, minHeight: 520)
        .allowsHitTesting(workspace.palette == nil)
        .overlay(alignment: .top) {
            if let mode = workspace.palette {
                Palette(workspace: workspace, mode: mode, keys: keys).id(mode)
            }
        }
        .workspaceFileDrop(workspace)
        .background(WindowBridge(workspace: workspace, edited: workspace.dirty))
        .windowDismissBehavior(workspace.dirty ? .disabled : .automatic)
        .preferredColorScheme(themeScheme(theme))
        .alert(ProductIdentity.name, isPresented: Binding(get: { workspace.message != nil },
                                            set: { if !$0 { workspace.message = nil } })) {
            Button("OK") { workspace.message = nil }
        } message: { Text(workspace.message ?? "") }
        .sheet(item: $workspace.diff) { DiffSheet(preview: $0) }
        .onChange(of: phase) { _, value in if value == .active { workspace.refreshGit() } }
    }
}

struct WelcomeView: View {
    let workspace: Workspace
    let keys: KeyMap
    var body: some View {
        HStack(spacing: 54) {
            VStack(spacing: 20) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
                VStack(spacing: 5) {
                    Text(ProductIdentity.name).font(.system(size: 36, weight: .bold))
                    Text(ProductIdentity.company).font(.callout).foregroundStyle(.secondary)
                }
                VStack(spacing: 10) {
                    ForEach([Action.folder, .file, .create]) { action in
                        Button {
                            action.run(workspace)
                        } label: {
                            HStack {
                                Label(action.rawValue + "…", systemImage: action.symbol)
                                Spacer()
                                Text(keys.key(action)).foregroundStyle(.secondary)
                            }.frame(width: 202).padding(.vertical, 4)
                        }
                    }
                }
            }
            if !workspace.recent.isEmpty {
                Divider().frame(height: 305)
                VStack(alignment: .leading, spacing: 15) {
                    Text("Recent Projects").font(.headline)
                    ForEach(workspace.recent.prefix(5), id: \.self) { path in
                        let url = URL(fileURLWithPath: path)
                        Button { workspace.openFolder(url) } label: {
                            HStack {
                                Image(systemName: "folder.fill").foregroundStyle(.blue).font(.title2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url.lastPathComponent).fontWeight(.medium)
                                    Text((path as NSString).abbreviatingWithTildeInPath).font(.caption)
                                        .foregroundStyle(.secondary).truncationMode(.middle)
                                }.lineLimit(1)
                            }
                        }.buttonStyle(.plain)
                    }
                }.frame(width: 260, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.regularMaterial)
    }
}

struct EditorPane: View {
    @AppStorage("minimap") var minimap = false
    @AppStorage("sticky") var sticky = true
    @AppStorage("fontSize") var fontSize = 14
    let workspace: Workspace, pane: Pane, root: URL, keys: KeyMap
    var body: some View {
        VStack(spacing: 0) {
            if let tab = pane.current {
                TabStrip(workspace: workspace, pane: pane, tab: tab)
                Divider()
                Breadcrumbs(tab: tab, root: root)
                Divider()
                if let session = tab.find {
                    FindBar(tab: tab, session: session)
                    Divider()
                }
                HStack(spacing: 0) {
                    EditorSurface(tab: tab, active: workspace.pane === pane && workspace.palette == nil) {
                        if workspace.pane !== pane || pane.current !== tab {
                            workspace.activate(pane, tab, focus: false)
                        }
                    }
                    .id(tab.id)
                    .overlay(alignment: .topLeading) {
                        if !tab.suggestions.isEmpty { CompletionList(tab: tab) }
                        else if sticky { StickyDeclaration(tab: tab, fontSize: fontSize) }
                    }
                    if minimap {
                        Divider()
                        EditorMinimap(tab: tab).frame(width: 78)
                    }
                }
            } else {
                VStack(spacing: 19) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 38, weight: .medium)).foregroundStyle(.tertiary)
                    Text(root.lastPathComponent).font(.title2.weight(.semibold))
                    VStack(spacing: 13) {
                        ForEach([Action.quick, .create, .palette, .terminal]) { action in
                            Button { action.run(workspace) } label: {
                                HStack {
                                    Text(action.rawValue)
                                    Spacer()
                                    Text(keys.key(action)).monospacedDigit().foregroundStyle(.secondary)
                                }.frame(width: 196)
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(EditorPaper())
    }
}

struct TabStrip: View {
    let workspace: Workspace, pane: Pane, tab: EditorTab
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(pane.tabs) { item in
                        let current = item === tab
                        HStack(spacing: 6) {
                            if item.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                            else { FileGlyph(name: item.doc.url.lastPathComponent) }
                            Text(item.doc.url.lastPathComponent).lineLimit(1).font(.callout)
                            Button { workspace.close(item, in: pane) } label: {
                                Image(systemName: item.doc.dirty ? "circle.fill" : "xmark")
                                    .font(.system(size: item.doc.dirty ? 7 : 9, weight: .medium))
                                    .frame(width: 16, height: 18).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                                .help(item.doc.dirty ? "Close Tab (unsaved)" : "Close Tab")
                        }
                        .padding(.leading, 13).padding(.trailing, 7).frame(height: 35)
                        .background { if current { EditorPaper() } }
                        .overlay(alignment: .bottom) {
                            if current && workspace.pane === pane { Color.accentColor.frame(height: 2) }
                        }
                        .contentShape(Rectangle()).onTapGesture { workspace.activate(pane, item) }
                        .contextMenu {
                            Button(item.isPinned ? "Unpin Tab" : "Pin Tab") { pane.togglePin(item) }
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.doc.url]) }
                            Button("Close Tab") { workspace.close(item, in: pane) }
                        }
                        .id(item.id).help(item.doc.url.path)
                        Divider().frame(height: 21)
                    }
                }
            }.scrollIndicators(.hidden)
                .onChange(of: tab.id, initial: true) { _, id in reader.scrollTo(id) }
        }.frame(height: 35).background(Color(nsColor: .windowBackgroundColor))
    }
}

struct CompletionList: View {
    let tab: EditorTab
    var body: some View {
        GeometryReader { geo in
            let width = min(378, geo.size.width - 12)
            let height = min(CGFloat(tab.suggestions.count * 26 + 8), 216, geo.size.height - 10)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tab.suggestions.indices, id: \.self) { i in
                            let item = tab.suggestions[i]
                            Button { tab.acceptSuggestion(i) } label: {
                                HStack {
                                    Text(item.label).font(.system(.callout, design: .monospaced))
                                    Spacer()
                                    Text(item.detail).foregroundStyle(.secondary).font(.caption)
                                }.padding(.horizontal, 8).frame(height: 26).lineLimit(1)
                                    .background(tab.highlighted == i ? Color.accentColor.opacity(0.22) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(i)
                        }
                    }.padding(4)
                }.onChange(of: tab.highlighted) { _, i in reader.scrollTo(i) }
            }
            .frame(width: width, height: height).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .shadow(color: .black.opacity(0.2), radius: 10, y: 5)
            .offset(x: max(4, min(tab.popupPoint.x, geo.size.width - width - 6)),
                    y: max(4, tab.popupPoint.y + height <= geo.size.height ? tab.popupPoint.y : tab.popupPoint.y - height - 28))
        }
    }
}

struct StatusBar: View {
    let workspace: Workspace
    @AppStorage("vim") private var vim = false
    var body: some View {
        HStack(spacing: 14) {
            if let git = workspace.git {
                Button { workspace.show(.git) } label: {
                    Label(git.branch, systemImage: "arrow.triangle.branch").lineLimit(1)
                }.help("Source Control")
            }
            Button { workspace.show(.issues) } label: {
                Label("\(workspace.issues)", systemImage: "exclamationmark.triangle")
            }.help("Show Issues")
            if !workspace.languageStatus.isEmpty {
                Text(workspace.languageStatus).lineLimit(1).help(workspace.languageStatus)
            }
            Spacer(minLength: 4)
            if let tab = workspace.tab {
                if workspace.externalChanges[tab.doc.url] != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help(workspace.externalChanges[tab.doc.url] ?? "")
                }
                if let notice = tab.editorNotice { Text(notice).lineLimit(1).help(notice) }
                if vim { Text(tab.mode.rawValue).fontWeight(.medium) }
                if tab.selections.count > 1 { Text("\(tab.selections.count) cursors") }
                if tab.doc.saving { Text("Saving…") }
                Text("Ln \(tab.line + 1), Col \(tab.column + 1)").monospacedDigit()
                ProjectIndentMenu()
                Text("UTF-8")
                Text(tab.doc.newline == "\r\n" ? "CRLF" : "LF")
                Text(languageName(tab.doc.url))
            }
        }.font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
            .padding(.horizontal, 14).frame(height: 26).background(.bar)
    }
    func languageName(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "swift": "Swift"
        case "rs": "Rust"
        default: "Plain Text"
        }
    }
}
