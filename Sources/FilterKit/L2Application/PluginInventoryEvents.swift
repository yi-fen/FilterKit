import Foundation

/// Broadcast after plugin files or their effective association configuration change.
/// Views still re-read the filesystem; this event is only an invalidation signal.
public extension Notification.Name {
    static let filterKitPluginInventoryDidChange = Notification.Name("FilterKit.PluginInventoryDidChange")
}
