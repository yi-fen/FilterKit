import XCTest
import FilterKitCore

final class ApplicationInventoryQueryTests: XCTestCase {
    func testDefaultFilterHidesOnlyKnownSystemAppsAndRetainsUnknown() {
        let user = ApplicationDescriptor(bundleIdentifier: "com.example.user", displayName: "User", bundleURL: nil, kind: .user)
        let system = ApplicationDescriptor(bundleIdentifier: "com.apple.settings", displayName: "Settings", bundleURL: nil, kind: .system)
        let unknown = ApplicationDescriptor(bundleIdentifier: "com.example.unknown", displayName: "Unknown", bundleURL: nil, kind: .unknown)
        let result = ApplicationInventoryQuery.filter([system, unknown, user])
        XCTAssertEqual(Set(result.map(\.bundleIdentifier)), Set([user.bundleIdentifier, unknown.bundleIdentifier]))
    }

    func testSearchMatchesNameAndBundleIdentifier() {
        let app = ApplicationDescriptor(bundleIdentifier: "org.example.reader", displayName: "Book Reader", bundleURL: nil)
        XCTAssertEqual(ApplicationInventoryQuery.filter([app], searchText: "reader").count, 1)
        XCTAssertEqual(ApplicationInventoryQuery.filter([app], searchText: "missing").count, 0)
    }

    func testSystemFilterCanIncludeSystemApplications() {
        let app = ApplicationDescriptor(bundleIdentifier: "com.apple.settings", displayName: "Settings", bundleURL: nil, kind: .system)
        XCTAssertTrue(ApplicationInventoryQuery.filter([app]).isEmpty)
        XCTAssertEqual(ApplicationInventoryQuery.filter([app], filter: .includeSystem).count, 1)
    }
    func testPresentationSearchPreservesCanonicalInventoryOrder() {
        let first = ApplicationDescriptor(bundleIdentifier: "com.example.z", displayName: "Reader Z", bundleURL: nil)
        let second = ApplicationDescriptor(bundleIdentifier: "com.example.a", displayName: "Reader A", bundleURL: nil)
        let system = ApplicationDescriptor(bundleIdentifier: "com.apple.reader", displayName: "Reader System", bundleURL: nil, kind: .system)
        let result = ApplicationInventoryQuery.filterPreservingInventoryOrder(
            [first, second, system], searchText: "reader")
        XCTAssertEqual(result.map(\.bundleIdentifier), [first.bundleIdentifier, second.bundleIdentifier])
    }

    func testPresentationSearchDoesNotChangeInventoryWhenQueryChanges() {
        let app = ApplicationDescriptor(bundleIdentifier: "org.example.reader", displayName: "Book Reader", bundleURL: nil)
        let inventory = [app]
        XCTAssertEqual(ApplicationInventoryQuery.filterPreservingInventoryOrder(inventory, searchText: "book").count, 1)
        XCTAssertEqual(ApplicationInventoryQuery.filterPreservingInventoryOrder(inventory, searchText: "missing").count, 0)
        XCTAssertEqual(inventory.count, 1)
    }

}
