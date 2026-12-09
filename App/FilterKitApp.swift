import SwiftUI
import FilterKit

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
        }
    }
}
