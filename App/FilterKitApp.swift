import SwiftUI
import FilterKitComposition
import FilterKitPresentation

@main
struct FilterKitApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView(store: FilterKitFactory.sharedStore)
        }
    }
}
