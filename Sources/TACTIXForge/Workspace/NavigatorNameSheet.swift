import SwiftUI

struct NavigatorNameSheet: View {
    let workspace: Workspace
    let prompt: NavigatorFilePrompt
    @State private var name: String
    @State private var error: String?
    @State private var working = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, prompt: NavigatorFilePrompt) {
        self.workspace = workspace
        self.prompt = prompt
        _name = State(initialValue: prompt.initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.title).font(.headline)
            Label(prompt.folder.path, systemImage: "folder")
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            TextField("Name", text: $name).focused($focused)
                .onAppear { focused = true }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.source == nil ? "Create" : "Rename") {
                    working = true
                    Task {
                        do {
                            if let source = prompt.source, let stamp = prompt.stamp {
                                try await workspace.rename(source, to: name, expecting: stamp)
                            } else {
                                try await workspace.createFolder(in: prompt.folder, name: name)
                            }
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                            working = false
                            focused = true
                        }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty || name == prompt.initialName)
            }
        }
        .padding(20).frame(width: 380)
        .disabled(working).interactiveDismissDisabled(working)
    }
}
