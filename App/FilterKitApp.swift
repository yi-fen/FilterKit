import SwiftUI
import FilterKitCore

@main
struct FilterKitApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                ApplicationsView()
                    .tabItem { Label("Applications", systemImage: "square.grid.2x2") }
                PluginsView()
                    .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            }
            .task(priority: .utility) {
                // Recover abandoned workspaces after process termination. The
                // cleaner skips any workspace protected by a live advisory lease.
                _ = await Task.detached(priority: .utility) {
                    AuthorizedInputStager().removeExpiredWorkspaces()
                }.value
            }
        }
    }
}
