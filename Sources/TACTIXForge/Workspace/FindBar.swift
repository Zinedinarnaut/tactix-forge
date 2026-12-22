import SwiftUI

struct FindBar: View {
    let tab: EditorTab
    @Bindable var session: FindSession
    @FocusState private var queryFocused: Bool

    private var position: String {
        if session.searching { return "Searching…" }
        if let error = session.error { return error }
        if session.query.isEmpty { return "" }
        if let index = session.results.firstIndex(of: tab.selection.range) {
            return "\(index + 1) of \(session.results.count)"
        }
        return "\(session.results.count) matches"
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 7) {
                Button { session.replacing.toggle() } label: {
                    Image(systemName: session.replacing ? "chevron.down" : "chevron.right").frame(width: 10)
                }.buttonStyle(.plain).accessibilityLabel("Show replacement controls")
                TextField("Find in file", text: $session.query).focused($queryFocused)
                    .help("Case-sensitive literal text")
                    .onSubmit { session.move(tab, backward: NSEvent.modifierFlags.contains(.shift)) }
                    .onChange(of: session.query) { session.refresh(for: tab) }
                if !position.isEmpty {
                    Text(position).foregroundStyle(.secondary).font(.caption).monospacedDigit()
                        .lineLimit(1).help(position)
                }
                ControlGroup {
                    Button("Previous", systemImage: "chevron.up") { session.move(tab, backward: true) }
                    Button("Next", systemImage: "chevron.down") { session.move(tab) }
                }.labelsHidden().disabled(!session.hasResults)
                Button("Close Find", systemImage: "xmark") { session.close(tab) }
                    .buttonStyle(.borderless).labelStyle(.iconOnly)
            }
            if session.replacing {
                HStack {
                    TextField("Replace with", text: $session.replacement)
                        .onSubmit { session.replace(tab, all: false) }
                    Button("Replace") { session.replace(tab, all: false) }.disabled(!session.hasResults)
                    Button("All") { session.replace(tab, all: true) }.disabled(!session.hasResults)
                        .help("Replace all in this file")
                }.padding(.leading, 17)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .controlSize(.small).textFieldStyle(.roundedBorder)
        .background(.bar)
        .onChange(of: session.focusID, initial: true) { _, _ in queryFocused = true }
        .onExitCommand { session.close(tab) }
    }
}
