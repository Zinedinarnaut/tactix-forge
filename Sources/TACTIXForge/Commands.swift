import SwiftUI

enum PaletteMode { case commands, files, symbols }

enum Action: String, CaseIterable, Identifiable {
    case folder = "Open Folder", file = "Open File", create = "New File", save = "Save", close = "Close Tab"
    case quick = "Quick Open", palette = "Command Palette", search = "Find in Project"
    case terminal = "Toggle Terminal", split = "Toggle Split Editor", complete = "Show Completions"
    case explorer = "Show Files", git = "Show Source Control", issues = "Show Issues", reload = "Refresh Workspace"

    case below = "Toggle Split Below", pin = "Toggle Tab Pin", symbols = "Go to Project Symbol"
    case find = "Find in File", replace = "Replace in File", next = "Find Next", previous = "Find Previous"
    case aboveCaret = "Add Cursor Above", belowCaret = "Add Cursor Below"
    case selectNext = "Select Next Occurrence", selectAllMatches = "Select All Occurrences"
    case comment = "Toggle Line Comment", bracket = "Jump to Matching Bracket"
    case fold = "Toggle Fold", expand = "Unfold All"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .folder: "folder.badge.plus"
        case .file: "doc"
        case .create: "doc.badge.plus"
        case .save: "square.and.arrow.down"
        case .close: "xmark"
        case .quick: "doc.text.magnifyingglass"
        case .palette: "command"
        case .search: Navigator.search.symbol
        case .terminal: "terminal"
        case .split: "rectangle.split.2x1"
        case .complete: "text.append"
        case .explorer: Navigator.files.symbol
        case .git: Navigator.git.symbol
        case .issues: Navigator.issues.symbol
        case .reload: "arrow.clockwise"
        case .below: "rectangle.split.1x2"
        case .symbols: "function"
        case .pin: "pin"
        case .find: "magnifyingglass"
        case .replace: "arrow.triangle.2.circlepath"
        case .next: "chevron.down"
        case .previous: "chevron.up"
        case .aboveCaret: "arrow.up.to.line"
        case .belowCaret: "arrow.down.to.line"
        case .selectNext: "selection.pin.in.out"
        case .selectAllMatches: "selection.pin.in.out"
        case .comment: "text.bubble"
        case .bracket: "curlybraces"
        case .fold: "chevron.right"
        case .expand: "chevron.down"
        }
    }
    var defaultKey: String {
        switch self {
        case .folder: "⇧⌘O"
        case .file: "⌘O"
        case .create: "⌘N"
        case .save: "⌘S"
        case .close: "⌘W"
        case .quick: "⌘P"
        case .palette: "⇧⌘P"
        case .search: "⇧⌘F"
        case .terminal: "⌃`"
        case .split: "⌘\\"
        case .complete: "⌥⎋"
        case .explorer: "⌘1"
        case .git: "⌘2"
        case .issues: "⌘3"
        case .reload: "⇧⌘R"
        case .below: "⇧⌘\\"
        case .symbols: "⌘T"
        case .pin: "⌃⌘P"
        case .find: "⌘F"
        case .replace: "⌥⌘F"
        case .next: "⌘G"
        case .previous: "⇧⌘G"
        case .aboveCaret: "⌥⌘↑"
        case .belowCaret: "⌥⌘↓"
        case .selectNext: "⌘D"
        case .selectAllMatches: "⇧⌘L"
        case .comment: "⌘/"
        case .bracket: "⌃⌘M"
        case .fold: "⌥⌘["
        case .expand: "⌥⌘]"
        }
    }

    @MainActor func enabled(_ w: Workspace) -> Bool {
        switch self {
        case .save: w.tab?.doc.dirty == true && w.tab?.doc.saving == false
        case .split, .below, .pin, .close, .find, .replace, .aboveCaret, .belowCaret, .selectNext,
             .selectAllMatches: w.tab != nil
        case .bracket, .comment, .fold: ["swift", "rs"].contains(w.tab?.doc.url.pathExtension.lowercased() ?? "")
        case .expand: w.tab?.folds.isEmpty == false
        case .next, .previous: w.tab?.find?.hasResults == true
        case .complete: w.tab?.doc.language != nil
        case .create, .folder, .file, .palette: true
        default: w.root != nil
        }
    }

    @MainActor func run(_ w: Workspace) {
        guard enabled(w) else { return }
        w.palette = nil
        switch self {
        case .folder: w.chooseFolder()
        case .file: w.chooseFile()
        case .create: w.newFile()
        case .save: w.save()
        case .close: if let tab = w.tab { w.close(tab, in: w.pane) }
        case .quick: w.palette = .files
        case .palette: w.palette = .commands
        case .search: w.show(.search)
        case .git: w.show(.git)
        case .issues: w.show(.issues)
        case .explorer: w.show(.files)
        case .terminal:
            w.showTerminal.toggle()
            if !w.showTerminal { w.tab?.focus() }
        case .split: w.split()
        case .below: w.splitBelow()
        case .symbols: w.palette = .symbols
        case .pin:
            if let tab = w.tab { w.pane.togglePin(tab); tab.focus() }
        case .find, .replace: w.tab?.presentFind(replace: self == .replace)
        case .next, .previous:
            if let tab = w.tab { tab.find?.move(tab, backward: self == .previous) }
        case .aboveCaret, .belowCaret: w.tab?.view?.addCaret(self == .aboveCaret ? -1 : 1)
        case .selectNext, .selectAllMatches:
            w.tab?.focus()
            w.tab?.selectOccurrences(all: self == .selectAllMatches)
        case .comment: w.tab?.view?.toggleComment()
        case .bracket: w.tab?.jumpToBracket()
        case .fold: w.tab?.toggleFold()
        case .expand: w.tab?.expandAll()
        case .complete:
            w.tab?.focus()
            w.tab?.suggest()
        case .reload: w.refresh()
        }
    }
}

@MainActor @Observable final class KeyMap {
    var keys = UserDefaults.standard.dictionary(forKey: "keyBindings") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(keys, forKey: "keyBindings") }
    }
    func key(_ action: Action) -> String { keys[action.rawValue] ?? action.defaultKey }
    func shortcut(_ action: Action) -> KeyboardShortcut {
        let value = key(action)
        var modifiers: EventModifiers = []
        if value.contains("⇧") { modifiers.insert(.shift) }
        if value.contains("⌘") { modifiers.insert(.command) }
        if value.contains("⌥") { modifiers.insert(.option) }
        if value.contains("⌃") { modifiers.insert(.control) }
        let key: KeyEquivalent
        switch value.last {
        case "⎋": key = .escape
        case "↑": key = .upArrow
        case "↓": key = .downArrow
        default: key = KeyEquivalent(value.lowercased().last ?? " ")
        }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    func assign(_ event: NSEvent, to action: Action) -> Bool {
        let f = event.modifierFlags
        guard !f.intersection([.command, .control, .option]).isEmpty,
              let char = event.characters(byApplyingModifiers: [])?.uppercased(), char.count == 1,
              char.first?.isASCII == true, !char.first!.isWhitespace else { return false }
        let key = (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "")
            + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + char
        guard !["⌘Q","⌘C","⌘V","⌘X","⌘A","⌘Z","⇧⌘Z","⌘,","⌘M","⌘H","⇧⌘N"].contains(key),
              !Action.allCases.contains(where: { $0 != action && self.key($0) == key }) else { return false }
        keys[action.rawValue] = key
        return true
    }
}

struct TACTIXForgeCommands: Commands {
    @FocusedValue(Workspace.self) private var workspace
    @Environment(\.openWindow) private var openWindow
    let keys: KeyMap

    @ViewBuilder private func command(_ action: Action) -> some View {
        Button(action.rawValue) {
            if let workspace { action.run(workspace) }
        }
        .keyboardShortcut(keys.shortcut(action))
        .disabled(workspace.map { action.enabled($0) } != true)
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(ProductIdentity.name)") { CompanyWordmark.showAboutPanel() }
        }
        CommandGroup(replacing: .newItem) {
            command(.create)
            Button("New Window") { openWindow(id: "workspace") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            command(.file)
            command(.folder)
            Button("Add Folder to Workspace…") { workspace?.chooseAdditionalFolder() }
                .disabled(workspace?.root == nil)
            Menu("Open Recent") {
                ForEach(workspace?.recent ?? [], id: \.self) { path in
                    Button(path) { workspace?.openFolder(URL(fileURLWithPath: path)) }
                }
            }.disabled(workspace?.recent.isEmpty != false)
        }
        CommandGroup(replacing: .saveItem) {
            command(.save)
            command(.close)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            command(.find)
            command(.replace)
            command(.next)
            command(.previous)
        }
        CommandMenu("Editor") {
            command(.aboveCaret)
            command(.belowCaret)
            command(.selectNext)
            command(.selectAllMatches)
            Divider()
            command(.bracket)
            command(.fold)
            command(.expand)
            Divider()
            command(.comment)
            command(.complete)
        }
        CommandMenu("Workspace") {
            command(.palette)
            command(.quick)
            command(.symbols)
            command(.search)
            Divider()
            command(.split)
            command(.below)
            command(.pin)
            command(.terminal)
            Divider()
            command(.explorer)
            command(.git)
            command(.issues)
            command(.reload)
        }
        SidebarCommands()
    }
}
