import TACTIXForgeEngine
import SwiftUI

extension View {
    func workspaceFileDrop(_ workspace: Workspace) -> some View {
        dropDestination(for: URL.self, isEnabled: true) { urls, _ in
            let session = workspace.tracking
            Task {
                guard workspace.tracking === session else { return }
                do { try await workspace.openDropped(urls) }
                catch { if workspace.tracking === session { workspace.message = error.localizedDescription } }
            }
        }
    }
}

extension Workspace {
    /// Validate the entire drop first. Opening a folder can replace a project,
    /// so it is always a standalone action, including when dropped from Finder.
    func openDropped(_ urls: [URL]) async throws {
        guard !urls.isEmpty, urls.allSatisfy({ url in
            url.isFileURL && url.path.hasPrefix("/") && ["", "localhost"].contains(url.host ?? "")
        }) else { throw NavigatorFileError.drop }
        var session = tracking
        var locations: [FileLocation] = []
        for url in urls {
            let location = try await io.resolve(url)
            guard tracking === session else { return }
            guard !location.isDirectory || urls.count == 1 else { throw NavigatorFileError.drop }
            locations.append(location)
        }
        for location in locations {
            let initialOpen = root == nil
            await open(location.url, directoryOnly: location.isDirectory).value
            if initialOpen && root == location.url.deletingLastPathComponent() {
                session = tracking
            }
            guard tracking === session else { return }
        }
    }
}
