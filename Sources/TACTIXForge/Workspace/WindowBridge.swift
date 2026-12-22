import SwiftUI

struct WindowBridge: NSViewRepresentable {
    let workspace: Workspace
    let edited: Bool
    @EnvironmentObject private var delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    final class Host: NSView {
        var attach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attach?(window) }
        }
    }

    func makeNSView(context: Context) -> Host {
        let view = Host()
        view.attach = { [weak delegate, weak workspace, openWindow] window in
            guard let workspace else { return }
            delegate?.attach(workspace, to: window) { openWindow(id: "workspace") }
        }
        return view
    }

    func updateNSView(_ view: Host, context: Context) {
        let represented = workspace.tab?.doc.url ?? workspace.root
        DispatchQueue.main.async {
            guard let window = view.window, workspace.window === window else { return }
            window.representedURL = represented
            window.isDocumentEdited = edited
        }
    }
}
