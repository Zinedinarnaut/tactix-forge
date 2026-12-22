import TACTIXForgeEngine
import SwiftUI

struct Palette: View {
    let workspace: Workspace, mode: PaletteMode, keys: KeyMap
    @State private var query = ""
    @State private var index = 0
    @State private var matchingPaths: [String] = []
    @State private var matchedQuery: String?
    @State private var symbols = [ProjectSymbol]()

    private var placeholder: String {
        switch mode {
        case .commands: "Type a command"
        case .files: "Find a file by name or path"
        case .symbols: "Find a Swift or Rust declaration"
        }
    }

    private var results: [String] {
        if mode == .commands {
            return Action.allCases.filter {
                $0 != .palette && $0.enabled(workspace) && (query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query))
            }.map(\.rawValue)
        }
        if mode == .symbols { return matchedQuery == query ? symbols.map(\.title) : [] }
        if query.isEmpty { return Array(workspace.files.prefix(80)) }
        return matchedQuery == query ? matchingPaths : []
    }

    var body: some View {
        let rows = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.14).onTapGesture { dismiss() }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: mode == .commands ? "command" : "magnifyingglass").foregroundStyle(.secondary)
                    PaletteInput(text: $query, placeholder: placeholder,
                                 move: { delta in index = max(0, min(index + delta, rows.count - 1)) },
                                 submit: { if rows.indices.contains(index) { pick(rows[index], at: index) } },
                                 cancel: dismiss)
                        .onChange(of: query) { index = 0 }
                }.font(.title3).padding(16)
                Divider()
                if rows.isEmpty {
                    Text(mode != .commands && matchedQuery != query && (!query.isEmpty || mode == .symbols) ? "Searching…" : "No matches")
                        .foregroundStyle(.secondary).padding()
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { i, title in
                                    Button { pick(title, at: i) } label: {
                                        HStack(spacing: 10) {
                                            if mode == .commands, let action = Action(rawValue: title) {
                                                Image(systemName: action.symbol).frame(width: 20)
                                                Text(title)
                                                Spacer()
                                                Text(keys.key(action)).font(.callout)
                                            } else if mode == .symbols && symbols.indices.contains(i) {
                                                Image(systemName: "function").frame(width: 20).foregroundStyle(.secondary)
                                                Text(title).fontWeight(.medium)
                                                Spacer()
                                                Text("\(symbols[i].path):\(symbols[i].line + 1)")
                                                    .font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                                            } else {
                                                FileGlyph(name: title)
                                                Text((title as NSString).lastPathComponent)
                                                Text((title as NSString).deletingLastPathComponent)
                                                    .foregroundStyle(.secondary).font(.caption).truncationMode(.middle)
                                                Spacer()
                                            }
                                        }.lineLimit(1).padding(.horizontal, 10).frame(height: 32)
                                            .background(i == index ? Color.accentColor.opacity(0.22) : .clear,
                                                        in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).id(i)
                                }
                            }
                        }.frame(height: CGFloat(min(rows.count, 10)) * 32)
                            .onChange(of: index) { _, value in reader.scrollTo(value) }
                    }.padding(6)
                }
            }
            .frame(width: 540).background(.thickMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.28), radius: 24, y: 12).padding(.top, 52)
        }
        .onExitCommand { dismiss() }
        .task(id: FilterKey(query: query, indexing: workspace.indexing)) { await filterPaths() }
    }

    private struct FilterKey: Equatable {
        var query: String
        var indexing: Bool
    }

    private func filterPaths() async {
        if mode == .symbols, workspace.root != nil {
            let key = query, folders = workspace.excludedFolders, scope = workspace.scope
            matchedQuery = nil
            do {
                try await Task.sleep(for: .milliseconds(140))
                let worker = Task.detached(priority: .userInitiated) {
                    try scope.symbols(key, excluding: folders)
                }
                let values = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                guard !Task.isCancelled && key == query else { return }
                symbols = values
                matchedQuery = key
            } catch {
                if !Task.isCancelled { workspace.message = error.localizedDescription; dismiss() }
            }
            return
        }
        guard mode == .files, !query.isEmpty else { return }
        let files = workspace.files, term = query
        let worker = Task.detached(priority: .userInitiated) {
            var matches: [String] = []
            for file in files {
                if Task.isCancelled || matches.count == 80 { break }
                if file.localizedCaseInsensitiveContains(term) { matches.append(file) }
            }
            return matches
        }
        let paths = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, query == term else { return }
        matchedQuery = term
        matchingPaths = paths
    }

    private func dismiss() { workspace.palette = nil; workspace.tab?.focus() }

    private func pick(_ item: String, at index: Int) {
        workspace.palette = nil
        if mode == .commands {
            Action(rawValue: item)?.run(workspace)
        } else if mode == .symbols {
            guard symbols.indices.contains(index), let file = workspace.scope.url(for: symbols[index].path) else { return }
            let symbol = symbols[index]
            workspace.open(file, line: symbol.line)
        } else if let url = workspace.scope.url(for: item) { workspace.open(url) }
    }
}

/// The overlay must own the field editor even when AppKit has just rebuilt
/// the split view. Route movement and submission without changing responders.
private struct PaletteInput: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: PaletteInput
        init(_ owner: PaletteInput) { self.owner = owner }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            owner.text = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): owner.move(-1)
            case #selector(NSResponder.moveDown(_:)): owner.move(1)
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            case #selector(NSResponder.insertNewline(_:)): owner.submit()
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBezeled = false
        field.focusRingType = .none
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 16)
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.owner = self
        if field.stringValue != text { field.stringValue = text }
    }
}
