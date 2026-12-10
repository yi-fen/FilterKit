import XCTest
@testable import FilterKitCore

final class ApplicationClassificationTests: XCTestCase {
    func testContainerApplicationIsClassifiedAsUser() {
        let url = URL(fileURLWithPath: "/var/containers/Bundle/Application/ABC/App.app")
        XCTAssertEqual(ApplicationClassification.classify(bundleURL: url), .user)
    }

    func testSystemApplicationIsClassifiedAsSystem() {
        let url = URL(fileURLWithPath: "/System/Applications/Settings.app")
        XCTAssertEqual(ApplicationClassification.classify(bundleURL: url), .system)
    }

    func testLaunchServicesUserTypeTakesPrecedenceOverPath() {
        let url = URL(fileURLWithPath: "/private/var/containers/Bundle/Application/ABC/App.app")
        XCTAssertEqual(ApplicationClassification.classify(applicationType: "User", bundleURL: url), .user)
    }

    func testLaunchServicesNonUserTypeIsSystem() {
        let url = URL(fileURLWithPath: "/private/preboot/random/Tool.app")
        XCTAssertEqual(ApplicationClassification.classify(applicationType: "System", bundleURL: url), .system)
    }

    func testMissingLaunchServicesTypeFallsBackToPath() {
        let url = URL(fileURLWithPath: "/System/Applications/Settings.app")
        XCTAssertEqual(ApplicationClassification.classify(applicationType: nil, bundleURL: url), .system)
    }

    func testApplicationDescriptorKeepsOptionalLaunchServicesMetadata() {
        let app = ApplicationDescriptor(
            bundleIdentifier: "com.example.app",
            displayName: " Example App ",
            bundleURL: URL(fileURLWithPath: "/var/containers/Bundle/Application/ABC/Example.app"),
            kind: .user,
            applicationType: "User",
            teamIdentifier: "ABCDE12345",
            shortVersion: "1.2.3"
        )
        XCTAssertEqual(app.displayName, "Example App")
        XCTAssertEqual(app.applicationType, "User")
        XCTAssertEqual(app.teamIdentifier, "ABCDE12345")
        XCTAssertEqual(app.shortVersion, "1.2.3")
    }

    func testUnknownPathIsNotIncorrectlyPromotedToSystem() {
        let url = URL(fileURLWithPath: "/private/preboot/random/Applications/Tool.app")
        XCTAssertEqual(ApplicationClassification.classify(bundleURL: url), .unknown)
    }
}
