import XCTest
@testable import FilterKitCore

final class NativeFallbackTransactionTests: XCTestCase {
    func testFallbackPlistIsGeneratedWithoutTargetBundleIdentifier() throws {
        let data = try NativeFallbackPlistFactory.make(bundleIdentifier: nil, dylibName: "Sample.dylib")
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], [])
        let metadata = try XCTUnwrap(root["FilterKit"] as? [String: Any])
        XCTAssertEqual(metadata["InstallationType"] as? String, "NativeFallback")
        XCTAssertNil(metadata["TargetBundleIdentifier"])
    }

    func testFallbackPlistIncludesProvidedTargetBundleIdentifier() throws {
        let data = try NativeFallbackPlistFactory.make(bundleIdentifier: "com.example.app", dylibName: "Sample.dylib")
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.app"])
    }

    func testConvertedArtifactValidationIsTypedSeparately() {
        let error = RootHideConversionFallbackError(sourceDebURL: URL(fileURLWithPath: "/tmp/input.deb"),
            reason: "invalid converted package", stage: .convertedArtifactValidation)
        XCTAssertEqual(error.stage, .convertedArtifactValidation)
    }

    func testRouterNeverAllowsFallbackAfterDPKGExecution() {
        let router = UnifiedInstallRouter()
        XCTAssertEqual(router.recovery(for: .dpkgExecution), .none)
        XCTAssertEqual(router.recovery(for: .nativeDeployment), .none)
        XCTAssertEqual(router.recovery(for: .rootHideConversion), .nativeFallback)
        XCTAssertEqual(router.recovery(for: .convertedArtifactValidation), .nativeFallback)
    }

    func testTypedFallbackErrorCarriesOriginalStagedDeb() {
        let url = URL(fileURLWithPath: "/tmp/authorized.deb")
        let error = RootHideConversionFallbackError(sourceDebURL: url, reason: "conversion failed")
        XCTAssertEqual(error.sourceDebURL, url)
        XCTAssertEqual(error.stage, .rootHideConversion)
        XCTAssertTrue(error.localizedDescription.contains("conversion failed"))
    }
}
