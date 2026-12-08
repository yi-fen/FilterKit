import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction

public actor ApplicationService: ApplicationCatalogProviding {
    private let provider: any ApplicationDiscoveryProviding
    private let cache: ApplicationCache

    public init(provider: any ApplicationDiscoveryProviding, cache: ApplicationCache = ApplicationCache()) {
        self.provider = provider; self.cache = cache
    }

    public func applications(forceRefresh: Bool = false) async throws -> ApplicationSnapshot {
        try await cache.load(using: provider, forceRefresh: forceRefresh)
    }

    public func applicationSnapshot() async -> ApplicationSnapshot? { await cache.currentSnapshot() }
    public func application(bundleIdentifier: String) async -> ApplicationDescriptor? {
        await cache.currentSnapshot()?.applications.first { $0.bundleIdentifier == bundleIdentifier }
    }
    public func markInventoryStale() async { await cache.markStale() }
    public func invalidateCache() async { await cache.invalidate() }
}
