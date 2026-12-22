import SwiftUI

struct Preferences: View {
    let keys: KeyMap
    @AppStorage("theme") var theme = "System"
    @AppStorage("fontSize") var fontSize = 14
    @AppStorage("indent") var indent = 4
    @AppStorage("showWhitespace") var whitespace = false
    @AppStorage("caretStyle") var caretStyle = "bar"
    @AppStorage("fontName") var fontName = ""
    @AppStorage("ligatures") var ligatures = false
    @AppStorage("sticky") var sticky = true
    @AppStorage("minimap") var minimap = false
    @AppStorage("vim") var vim = false
    private static let fonts = (NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []).sorted()
    @State private var recording: Action?
    @State private var monitor: Any?
    @State private var invalid = false
    var body: some View {
        TabView {
            Form {
                Picker("Appearance", selection: $theme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                Picker("Code font", selection: $fontName) {
                    Text("System Monospaced").tag("")
                    ForEach(Self.fonts, id: \.self) { name in
                        Text(NSFont(name: name, size: 12)?.displayName ?? name).tag(name)
                    }
                }
                Stepper("Text size     \(fontSize) pt", value: $fontSize, in: 10...28)
                Stepper("Indentation     \(indent) spaces", value: $indent, in: 1...8)
                Picker("Caret", selection: $caretStyle) {
                    Text("Bar").tag("bar")
                    Text("Block").tag("block")
                    Text("Underline").tag("underline")
                }.pickerStyle(.segmented)
                Toggle("Use font ligatures when available", isOn: $ligatures)
                Toggle("Show spaces and tabs", isOn: $whitespace)
                Toggle("Keep enclosing declaration visible", isOn: $sticky)
                Toggle("Show minimap", isOn: $minimap)
                Toggle("Vim navigation", isOn: $vim)
                    .help("Escape enters Normal mode. Press i to insert text.")
            }.formStyle(.grouped).tabItem { Label("Editor", systemImage: "textformat") }
            VStack {
                List(Action.allCases) { action in
                    HStack {
                        Text(action.rawValue)
                        Spacer()
                        Button(recording == action ? "Press keys…" : keys.key(action)) { record(action) }
                            .frame(minWidth: 90).buttonStyle(.bordered)
                    }
                }
                HStack {
                    Text(invalid ? "Choose a unique shortcut with ⌘, ⌃ or ⌥." : "Select a shortcut to change it. Escape cancels.")
                        .foregroundStyle(invalid ? Color.red : .secondary).font(.caption)
                    Spacer()
                    Button("Reset All") { stop(); keys.keys = [:] }
                }.padding([.horizontal, .bottom])
            }.onDisappear { stop() }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                    if recording != nil { stop() }
                }
                .tabItem { Label("Key Bindings", systemImage: "keyboard") }
        }.frame(width: 505, height: 490)
            .preferredColorScheme(themeScheme(theme))
    }

    private func record(_ action: Action) {
        stop()
        recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 || keys.assign(event, to: action) { stop() }
            else { invalid = true; NSSound.beep() }
            return nil
        }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        invalid = false
    }
}

func themeScheme(_ theme: String) -> ColorScheme? {
    switch theme {
    case "Light": .light
    case "Dark": .dark
    default: nil
    }
}
