import Foundation

/// Shared application inventory contract. Consumers such as PluginService must use this
/// catalog rather than triggering their own device-wide application scan.
public protocol ApplicationCatalogProviding: Sendable {
    /// Returns a usable inventory, scanning only when the shared cache is stale or expired.
    func applications(forceRefresh: Bool) async throws -> ApplicationSnapshot
    /// Returns the last published snapshot without initiating I/O; suitable for warm UI state.
    func applicationSnapshot() async -> ApplicationSnapshot?
    func application(bundleIdentifier: String) async -> ApplicationDescriptor?
}
