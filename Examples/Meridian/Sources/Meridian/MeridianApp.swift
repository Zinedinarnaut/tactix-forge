import SwiftUI

#if !arch(arm64)
#error("Meridian requires Apple Silicon.")
#endif

@main
struct MeridianApp: App {
    var body: some Scene {
        WindowGroup("Meridian") {
            WorldClockView()
        }
        .defaultSize(width: 560, height: 490)
        .windowResizability(.contentMinSize)
    }
}
