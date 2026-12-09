import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction

/// Single-flight inventory cache. A stale event invalidates in-flight publication while
/// retaining the last known-good snapshot for warm rendering.
public actor ApplicationCache {
    private var snapshot: ApplicationSnapshot?
    private var expiration: Date = .distantPast
    private var stale = false
    private var inFlight: (id: UUID, generation: UInt64, task: Task<ApplicationSnapshot, Error>)?
    private var generation: UInt64 = 0
    private let lifetime: TimeInterval

    public init(lifetime: TimeInterval = 60) { self.lifetime = max(0, lifetime) }

    public func load(using provider: any ApplicationDiscoveryProviding, forceRefresh: Bool = false) async throws -> ApplicationSnapshot {
        if !forceRefresh, !stale, Date() < expiration, let snapshot { return snapshot }
        // Requests arriving during the same scan share it. Re-check the generation after
        // suspension: a waiter must not publish/return a result invalidated while it waited.
        if let shared = inFlight {
            let result = try await shared.task.value
            guard generation == shared.generation else { throw CancellationError() }
            return result
        }

        let requestID = UUID()
        let requestGeneration = generation
        let task = Task.detached(priority: .utility) { [provider] in
            let result = try await provider.discoverApplications()
            let unique = Dictionary(result.applications.map { ($0.bundleIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
            let sorted = unique.values.sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.bundleIdentifier < $1.bundleIdentifier : order == .orderedAscending
            }
            return ApplicationSnapshot(applications: sorted, source: provider.providerIdentifier, diagnostics: result.diagnostics)
        }
        inFlight = (requestID, requestGeneration, task)
        do {
            let result = try await task.value
            guard generation == requestGeneration else { throw CancellationError() }
            if inFlight?.id == requestID {
                snapshot = result
                expiration = Date().addingTimeInterval(lifetime)
                stale = false
                inFlight = nil
            }
            return result
        } catch {
            if inFlight?.id == requestID { inFlight = nil }
            throw error
        }
    }

    public func currentSnapshot() -> ApplicationSnapshot? { snapshot }

    /// Keep the previous snapshot visible, but prevent an older in-flight scan from
    /// publishing after an install/uninstall/update notification.
    public func markStale() {
        generation &+= 1
        stale = true
        inFlight?.task.cancel()
        inFlight = nil
    }

    public func invalidate() {
        generation &+= 1
        snapshot = nil
        expiration = .distantPast
        stale = false
        inFlight?.task.cancel()
        inFlight = nil
    }
}
