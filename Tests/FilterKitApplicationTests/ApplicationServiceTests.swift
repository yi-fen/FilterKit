import XCTest
import FilterKitCore
import FilterKitPlatformAbstraction
import FilterKitApplicationServices
import FilterKitSharedState

private struct StubApplicationProvider: ApplicationDiscoveryProviding {
    let providerIdentifier = "tests.stub"
    let values: [ApplicationDescriptor]
    func discoverApplications() async throws -> ApplicationDiscoveryResult { ApplicationDiscoveryResult(applications: values, diagnostics: .init(rawProxyCount: values.count, acceptedCount: values.count)) }
}

final class ApplicationServiceTests: XCTestCase {
    func testServiceDeduplicatesAndSortsApplications() async throws {
        let a = ApplicationDescriptor(bundleIdentifier: "com.example.z", displayName: "Zulu", bundleURL: nil)
        let b = ApplicationDescriptor(bundleIdentifier: "com.example.a", displayName: "Alpha", bundleURL: nil)
        let service = ApplicationService(provider: StubApplicationProvider(values: [a, b, a]))
        let snapshot = try await service.applications()
        XCTAssertEqual(snapshot.applications.map(\.bundleIdentifier), ["com.example.a", "com.example.z"])
        XCTAssertEqual(snapshot.source, "tests.stub")
        XCTAssertEqual(snapshot.diagnostics.acceptedCount, 3)
        let catalogItem = await service.application(bundleIdentifier: "com.example.a")
        XCTAssertEqual(catalogItem?.displayName, "Alpha")
    }

    func testCatalogContractExposesSharedFullInventoryAndLookup() async throws {
        let first = ApplicationDescriptor(bundleIdentifier: "com.example.one", displayName: "One", bundleURL: nil)
        let second = ApplicationDescriptor(bundleIdentifier: "com.example.two", displayName: "Two", bundleURL: nil)
        let catalog: any ApplicationCatalogProviding = ApplicationService(
            provider: StubApplicationProvider(values: [first, second])
        )
        let snapshot = try await catalog.applications(forceRefresh: false)
        XCTAssertEqual(Set(snapshot.applications.map(\.bundleIdentifier)), Set([first.bundleIdentifier, second.bundleIdentifier]))
        let lookedUp = await catalog.application(bundleIdentifier: second.bundleIdentifier)
        let cachedSnapshot = await catalog.applicationSnapshot()
        XCTAssertEqual(lookedUp, second)
        XCTAssertEqual(cachedSnapshot, snapshot)
    }

    func testStorePublishesSuccessfulScan() async {
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.app", displayName: "Example", bundleURL: nil)
        let service = ApplicationService(provider: StubApplicationProvider(values: [app]))
        let store = FilterKitStore(applicationService: service)
        let state = await store.refreshApplications()
        XCTAssertEqual(state.applications, [app])
        XCTAssertNil(state.lastError)
        XCTAssertFalse(state.isLoading)
    }

    func testCacheInvalidatesSnapshot() async throws {
        let provider = StubApplicationProvider(values: [
            ApplicationDescriptor(bundleIdentifier: "com.example.app", displayName: "Example", bundleURL: nil)
        ])
        let cache = ApplicationCache(lifetime: 10)
        _ = try await cache.load(using: provider)
        let beforeInvalidation = await cache.currentSnapshot()
        XCTAssertNotNil(beforeInvalidation)
        await cache.invalidate()
        let snapshot = await cache.currentSnapshot()
        XCTAssertNil(snapshot)
    }
}

private actor OverlappingRefreshProvider: ApplicationDiscoveryProviding {
    nonisolated let providerIdentifier = "tests.overlapping-refresh"
    private(set) var calls = 0

    func discoverApplications() async throws -> ApplicationDiscoveryResult {
        calls += 1
        try await Task.sleep(for: .milliseconds(80))
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.concurrent", displayName: "Concurrent", bundleURL: nil)
        return ApplicationDiscoveryResult(applications: [app], diagnostics: .init(rawProxyCount: 1, acceptedCount: 1))
    }
}

extension ApplicationServiceTests {
    func testConcurrentStoreRefreshCallersBothReceivePublishedInventory() async {
        let provider = OverlappingRefreshProvider()
        let store = FilterKitStore(applicationService: ApplicationService(provider: provider))

        async let first = store.refreshApplications(force: false)
        try? await Task.sleep(for: .milliseconds(10))
        async let second = store.refreshApplications(force: false)
        let states = await (first, second)

        XCTAssertEqual(states.0.applications.map(\.bundleIdentifier), ["com.example.concurrent"])
        XCTAssertEqual(states.1.applications.map(\.bundleIdentifier), ["com.example.concurrent"])
        let finalState = await store.currentApplicationState()
        XCTAssertFalse(finalState.isLoading)
        let calls = await provider.calls
        XCTAssertEqual(calls, 1)
    }
}
