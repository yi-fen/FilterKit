import XCTest
import FilterKitCore

final class ApplicationClassificationPolicyTests: XCTestCase {
    func testKnownSystemBundlePathIsSystem() {
        let result = ApplicationClassificationPolicy.classify(
            bundleURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")
        )
        XCTAssertEqual(result.kind, .system)
        XCTAssertEqual(result.evidence, .systemApplicationsDirectory)
    }

    func testStandardAndLegacyContainerRootsAreUserApplications() {
        let paths = [
            "/var/containers/Bundle/Application/UUID/Example.app",
            "/private/var/containers/Bundle/Application/UUID/Example.app",
            "/var/mobile/Containers/Bundle/Application/UUID/Example.app"
        ]
        for path in paths {
            XCTAssertEqual(ApplicationClassificationPolicy.classify(bundleURL: URL(fileURLWithPath: path)).kind, .user, path)
        }
    }

    func testJailbreakAndRootHidePrefixesAreNotGuessedAsSystemOrUser() {
        let paths = [
            "/Applications/Cydia.app",
            "/var/jb/Applications/Example.app",
            "/var/mobile/Library/FilterKit/Example.app"
        ]
        for path in paths {
            let result = ApplicationClassificationPolicy.classify(bundleURL: URL(fileURLWithPath: path))
            XCTAssertEqual(result.kind, .unknown, path)
            XCTAssertEqual(result.evidence, .insufficientPathEvidence, path)
        }
    }
}
