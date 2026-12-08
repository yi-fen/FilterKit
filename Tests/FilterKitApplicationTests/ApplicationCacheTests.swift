import XCTest
import FilterKitCore
import FilterKitPlatformAbstraction
import FilterKitApplicationServices

private actor DelayedDiscovery: ApplicationDiscoveryProviding {
    nonisolated let providerIdentifier = "tests.delayed"
    private(set) var calls = 0
    func discoverApplications() async throws -> ApplicationDiscoveryResult {
        calls += 1
        try await Task.sleep(for: .milliseconds(30))
        return ApplicationDiscoveryResult(applications: [ApplicationDescriptor(bundleIdentifier: "com.example.app", displayName: "Example", bundleURL: nil)], diagnostics: .init(rawProxyCount: 1, acceptedCount: 1))
    }
    func callCount() -> Int { calls }
}

final class ApplicationCacheTests: XCTestCase {
    func testConcurrentRequestsShareOneDiscoveryTask() async throws {
        let provider = DelayedDiscovery()
        let cache = ApplicationCache(lifetime: 60)
        async let a = cache.load(using: provider)
        async let b = cache.load(using: provider)
        let results = try await (a, b)
        XCTAssertEqual(results.0.applications, results.1.applications)
        let callCount = await provider.callCount()
        XCTAssertEqual(callCount, 1)
    }

    func testInvalidationCancelsInFlightSnapshotPublication() async throws {
        let provider = SlowDiscovery()
        let cache = ApplicationCache(lifetime: 60)
        let request = Task { try await cache.load(using: provider) }
        try await Task.sleep(for: .milliseconds(10))
        await cache.invalidate()
        do {
            _ = try await request.value
            XCTFail("Invalidated discovery must not publish a snapshot")
        } catch is CancellationError {
            // Expected: invalidation advanced the cache generation.
        }
        let snapshot = await cache.currentSnapshot()
        XCTAssertNil(snapshot)
    }

    func testStaleEventCancelsInFlightPublicationAndNextRefreshSucceeds() async throws {
        let provider = SequencedDiscovery()
        let cache = ApplicationCache(lifetime: 60)
        _ = try await cache.load(using: provider) // Establish a last-known-good snapshot.
        let refresh = Task { try await cache.load(using: provider, forceRefresh: true) }
        try await Task.sleep(for: .milliseconds(20))
        await cache.markStale()
        do {
            _ = try await refresh.value
            XCTFail("A scan started before the stale event must not publish")
        } catch is CancellationError {
            // Expected: stale event invalidates publication without discarding the old snapshot.
        }
        let retained = await cache.currentSnapshot()
        XCTAssertEqual(retained?.applications.first?.displayName, "Snapshot 1")
        let refreshed = try await cache.load(using: provider)
        XCTAssertEqual(refreshed.applications.first?.displayName, "Snapshot 3")
    }

    func testEmptyInventoryIsAValidSuccessfulSnapshot() async throws {
        let provider = EmptyDiscovery()
        let cache = ApplicationCache(lifetime: 60)
        let snapshot = try await cache.load(using: provider)
        XCTAssertTrue(snapshot.applications.isEmpty)
        XCTAssertEqual(snapshot.diagnostics.rawProxyCount, 0)
        let cached = await cache.currentSnapshot()
        XCTAssertNotNil(cached)
    }

    func testSuccessfulSnapshotCanBeMarkedStaleWithoutBeingDiscarded() async throws {
        let provider = DelayedDiscovery()
        let cache = ApplicationCache(lifetime: 60)
        let snapshot = try await cache.load(using: provider)
        await cache.markStale()
        let retained = await cache.currentSnapshot()
        XCTAssertEqual(retained, snapshot)
    }
}

private struct SlowDiscovery: ApplicationDiscoveryProviding {
    let providerIdentifier = "tests.slow"
    func discoverApplications() async throws -> ApplicationDiscoveryResult {
        try await Task.sleep(for: .milliseconds(150))
        return ApplicationDiscoveryResult(applications: [ApplicationDescriptor(bundleIdentifier: "com.example.slow", displayName: "Slow", bundleURL: nil)], diagnostics: .init(rawProxyCount: 1, acceptedCount: 1))
    }
}

private struct EmptyDiscovery: ApplicationDiscoveryProviding {
    let providerIdentifier = "tests.empty"
    func discoverApplications() async throws -> ApplicationDiscoveryResult {
        ApplicationDiscoveryResult(applications: [], diagnostics: .init())
    }
}


private actor SequencedDiscovery: ApplicationDiscoveryProviding {
    nonisolated let providerIdentifier = "tests.sequenced"
    private var calls = 0

    func discoverApplications() async throws -> ApplicationDiscoveryResult {
        calls += 1
        let current = calls
        if current == 2 { try await Task.sleep(for: .seconds(2)) }
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.sequence", displayName: "Snapshot \(current)", bundleURL: nil)
        return ApplicationDiscoveryResult(applications: [app], diagnostics: .init(rawProxyCount: 1, acceptedCount: 1))
    }
}
