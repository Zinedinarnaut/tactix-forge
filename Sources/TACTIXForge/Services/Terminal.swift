import SwiftUI
import SwiftTerm

/// Keep the PTY alive when its pane is hidden. End it on explicit close,
/// workspace change or application exit.
@MainActor @Observable final class TerminalSession: NSObject, @preconcurrency LocalProcessTerminalViewDelegate {
    @ObservationIgnored private var view: LocalProcessTerminalView?
    var title = "Terminal"
    var ended = false
    var instance = UUID()

    func connect(at root: URL) -> LocalProcessTerminalView {
        if let view { return view }
        let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 220))
        terminal.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        terminal.processDelegate = self
        view = terminal
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        terminal.startProcess(executable: shell, args: ["-l"], currentDirectory: root.path)
        return terminal
    }

    func stop() {
        view?.processDelegate = nil
        if let terminal = view, terminal.process.running {
            let pid = terminal.process.shellPid
            if pid > 0 {
                // Interactive shells can ignore SIGTERM. A PTY hangup ends
                // the shell even if a DispatchIO read is still outstanding.
                kill(pid, SIGHUP)
                terminal.terminate()
                // terminate() cancels SwiftTerm's normal child monitor.
                DispatchQueue.global(qos: .utility).async {
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                }
            }
        }
        view = nil
        ended = false
        title = "Terminal"
        instance = UUID()
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title.isEmpty ? "Terminal" : title
    }
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        title = "Process exited" + (exitCode.map { " (\($0))" } ?? "")
        ended = true
    }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}

struct TerminalViewBridge: NSViewRepresentable {
    let session: TerminalSession
    let root: URL
    @Environment(\.colorScheme) private var scheme
    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let terminal = session.connect(at: root)
        DispatchQueue.main.async { [weak terminal] in terminal?.window?.makeFirstResponder(terminal) }
        return terminal
    }
    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {
        view.nativeBackgroundColor = scheme == .dark ? NSColor(srgbRed: 28/255, green: 29/255, blue: 32/255, alpha: 1) : .white
        view.nativeForegroundColor = scheme == .dark ? .white : .black
    }
}

struct TerminalPane: View {
    let workspace: Workspace
    let root: URL
    var body: some View {
        let session = workspace.terminal
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "terminal")
                Text(session.title).lineLimit(1)
                Spacer()
                Button { session.stop() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Restart Shell")
                Button {
                    workspace.showTerminal = false
                    workspace.tab?.focus()
                } label: { Image(systemName: "chevron.down") }.help("Hide Terminal")
            }
            .font(.callout).padding(.horizontal, 14).frame(height: 32)
            .buttonStyle(.borderless)
            Divider()
            TerminalViewBridge(session: session, root: root).id(session.instance)
                .padding(.horizontal, 10).padding(.vertical, 6).background(EditorPaper())
        }
        .frame(minHeight: 120, idealHeight: 230)
    }
}
