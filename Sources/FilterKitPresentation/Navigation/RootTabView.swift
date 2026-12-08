#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import FilterKitSharedState

public struct RootTabView: View {
    private let store: FilterKitStore
    public init(store: FilterKitStore) { self.store = store }
    public var body: some View {
        TabView {
            ApplicationsView(store: store).tabItem { Label("Applications", systemImage: "app") }
            PlaceholderPage(title: "Plugins", symbol: "puzzlepiece.extension").tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            PlaceholderPage(title: "Sources", symbol: "shippingbox").tabItem { Label("Sources", systemImage: "shippingbox") }
            PlaceholderPage(title: "Settings", symbol: "gearshape").tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

private struct PlaceholderPage: View {
    let title: String
    let symbol: String
    var body: some View { NavigationView { VStack(spacing: 8) { Image(systemName: symbol).font(.largeTitle); Text(title).font(.headline); Text("This section will be implemented in a later milestone.").font(.caption).foregroundStyle(.secondary) }.navigationTitle(title) } }
}
#endif
