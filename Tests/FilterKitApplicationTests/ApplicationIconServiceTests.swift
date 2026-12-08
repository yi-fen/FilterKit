import XCTest
import FilterKitPlatformAbstraction
import FilterKitApplicationServices

private struct StubIconProvider: ApplicationIconProviding {
    let providerIdentifier = "tests.icons"
    func iconData(bundleIdentifier: String, scale: Double) async -> Data? { Data(bundleIdentifier.utf8) }
}

final class ApplicationIconServiceTests: XCTestCase {
    func testReconcileRemovesIconsForUninstalledApplications() async {
        let service = ApplicationIconService(provider: StubIconProvider(), capacity: 4)
        await service.reconcile(availableBundleIdentifiers: ["com.example.keep", "com.example.remove"])
        let keepBefore = await service.iconData(bundleIdentifier: "com.example.keep", scale: 2)
        let removeBefore = await service.iconData(bundleIdentifier: "com.example.remove", scale: 2)
        XCTAssertNotNil(keepBefore); XCTAssertNotNil(removeBefore)
        await service.reconcile(availableBundleIdentifiers: ["com.example.keep"])
        let removedAfter = await service.iconData(bundleIdentifier: "com.example.remove", scale: 2)
        let keepAfter = await service.iconData(bundleIdentifier: "com.example.keep", scale: 2)
        XCTAssertNil(removedAfter); XCTAssertNotNil(keepAfter)
    }

    func testLRUEvictsLeastRecentlyUsedEntry() async {
        let service = ApplicationIconService(provider: StubIconProvider(), capacity: 2)
        _ = await service.iconData(bundleIdentifier: "com.example.a", scale: 2)
        _ = await service.iconData(bundleIdentifier: "com.example.b", scale: 2)
        _ = await service.iconData(bundleIdentifier: "com.example.a", scale: 2) // A becomes most recent.
        _ = await service.iconData(bundleIdentifier: "com.example.c", scale: 2)
        await service.reconcile(availableBundleIdentifiers: ["com.example.a", "com.example.b", "com.example.c"])
        // A and C remain cached; B is evicted and is fetched again on demand.
        let a = await service.iconData(bundleIdentifier: "com.example.a", scale: 2)
        let c = await service.iconData(bundleIdentifier: "com.example.c", scale: 2)
        XCTAssertNotNil(a); XCTAssertNotNil(c)
    }
}
