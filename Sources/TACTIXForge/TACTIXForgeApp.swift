import SwiftUI

@main struct TACTIXForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var keys: KeyMap

    init() {
        ProductIdentity.migratePreferences()
        _keys = State(initialValue: KeyMap())
    }

    var body: some Scene {
        WindowGroup(ProductIdentity.name, id: "workspace") {
            WorkspaceScene(keys: keys)
                .environmentObject(delegate)
        }
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1250, height: 790)
        .commands { TACTIXForgeCommands(keys: keys) }
        Settings { Preferences(keys: keys) }
    }
}

private struct WorkspaceScene: View {
    // Construct the project once per scene, including when SwiftUI rebuilds
    // the scene's content during a change of appearance or focus.
    @StateObject private var owner = Owner()
    let keys: KeyMap

    @MainActor private final class Owner: ObservableObject {
        let workspace = Workspace()
    }

    var body: some View {
        WorkspaceView(workspace: owner.workspace, keys: keys)
            .focusedSceneValue(owner.workspace)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private var pending = [[URL]]()
    private var receiving = Set<ObjectIdentifier>()
    private var newWindow: (() -> Void)?
    private(set) var opening: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func attach(_ workspace: Workspace, to window: NSWindow, newWindow: @escaping () -> Void) {
        guard workspace.window !== window else { return }
        self.newWindow = newWindow
        workspace.window = window
        window.tabbingMode = .disallowed
        NotificationCenter.default.addObserver(self, selector: #selector(closing(_:)),
                                                name: NSWindow.willCloseNotification, object: window)
        if !pending.isEmpty {
            open(pending.removeFirst(), in: workspace)
            if !pending.isEmpty { Task { newWindow() } }
        }
    }

    @objc private func closing(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        guard let owner = WorkspaceRegistry.all.first(where: { $0.window === window }) else { return }
        owner.window = nil
        owner.shutdown()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let windows = application.orderedWindows
        for url in urls where url.isFileURL {
            if let target = destination(for: url, windows: windows) {
                target.window?.makeKeyAndOrderFront(nil)
                if target.scope.urls.contains(url.standardizedFileURL) {
                    // Revealing a secondary root must preserve the whole workspace.
                    target.show(.files)
                } else {
                    open([url], in: target)
                }
            } else if !url.hasDirectoryPath, pending.last?.first?.hasDirectoryPath == false {
                pending[pending.count - 1].append(url)
            } else {
                // Finder can send open events before the initial scene attaches.
                pending.append([url])
                if pending.count == 1 { newWindow?() }
            }
        }
    }

    // Preserve the current project when Finder asks for an unrelated folder.
    func destination(for url: URL, windows: [NSWindow]) -> Workspace? {
        let live = WorkspaceRegistry.all.filter { $0.window != nil }
        let ordered = windows.compactMap { window in live.first { $0.window === window } }
        let owners = ordered + live.filter { owner in !ordered.contains { $0 === owner } }
        let path = url.standardizedFileURL
        let existing = owners.first { $0.scope.urls.contains(path) || $0.docs[path] != nil }
        if let existing { return existing }
        guard url.hasDirectoryPath else { return owners.first }
        return owners.first {
            $0.root == nil && $0.pane.opening == nil && !receiving.contains(ObjectIdentifier($0))
        }
    }

    // A pane's normal open supersedes any pending read. Serialize Finder
    // requests so every selected file becomes a tab, even across Apple events.
    private func open(_ urls: [URL], in workspace: Workspace) {
        let id = ObjectIdentifier(workspace)
        let claimed = receiving.insert(id).inserted
        opening = Task { [previous = opening, weak workspace] in
            defer { if claimed { receiving.remove(id) } }
            await previous?.value
            for url in urls {
                guard !Task.isCancelled, let workspace, workspace.window != nil else { return }
                await workspace.open(url).value
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let live = WorkspaceRegistry.all
        guard let owner = live.first(where: { $0.docs.values.contains(where: \.saving) })
                ?? live.first(where: \.dirty) else { return .terminateNow }
        owner.window?.makeKeyAndOrderFront(nil)
        return owner.confirmDiscard(live.flatMap { $0.docs.values }) ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        opening?.cancel()
        for workspace in WorkspaceRegistry.all { workspace.shutdown() }
    }
}
