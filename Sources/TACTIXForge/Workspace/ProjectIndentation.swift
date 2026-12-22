import SwiftUI

extension EnvironmentValues {
    @Entry var projectIndent: Binding<Int> = .constant(0)
}

/// Zero inherits the app setting. Persist the override outside the user's
/// project and propagate it to both panes, including views opened later.
struct ProjectIndentation: ViewModifier {
    @AppStorage private var width: Int
    init(root: URL) {
        _width = AppStorage(wrappedValue: 0, "TACTIXForge.Indent." + root.path)
    }

    func body(content: Content) -> some View {
        content.environment(\.projectIndent, $width)
    }
}

struct ProjectIndentMenu: View {
    @Environment(\.projectIndent) private var override
    @AppStorage("indent") private var global = 4
    var body: some View {
        let effective = (1...8).contains(override.wrappedValue) ? override.wrappedValue : global
        Menu {
            Picker("Project Indentation", selection: override) {
                Text("Use App Setting (\(global))").tag(0)
                ForEach(1...8, id: \.self) { n in
                    Text(n == 1 ? "1 Space" : "\(n) Spaces").tag(n)
                }
            }.pickerStyle(.inline)
        } label: {
            Text(effective == 1 ? "1 Space" : "\(effective) Spaces")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Indentation for this project")
    }
}
