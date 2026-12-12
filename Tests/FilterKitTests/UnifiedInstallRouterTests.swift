import XCTest
@testable import FilterKitCore

final class UnifiedInstallRouterTests: XCTestCase {
    private let router = UnifiedInstallRouter()

    func testCompleteDebRemainsDPKGOwned() throws {
        let inspection = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/plugin.deb"),
            kind: .deb, route: .dpkg, pluginIdentifier: "plugin")
        XCTAssertEqual(try router.route(for: inspection), .dpkg)
    }

    func testNativeInputsRemainNative() throws {
        for kind: PluginInputKind in [.dylib, .plist, .zip] {
            let inspection = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/input"),
                kind: kind, route: .nativeFiles, pluginIdentifier: "plugin")
            XCTAssertEqual(try router.route(for: inspection), .native)
        }
    }

    func testRejectsContradictoryInspectionRoute() {
        let inspection = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/plugin.deb"),
            kind: .deb, route: .nativeFiles, pluginIdentifier: "plugin")
        XCTAssertThrowsError(try router.route(for: inspection))
    }

    func testOnlyConfirmedIncompletePluginDebCanUseNativeRoute() throws {
        let confirmed = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/plugin.deb"),
            kind: .deb, route: .nativeFiles, pluginIdentifier: "plugin",
            confirmedIncompletePluginDeb: true)
        XCTAssertEqual(try router.route(for: confirmed), .native)

        let unconfirmed = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/plugin.deb"),
            kind: .deb, route: .nativeFiles, pluginIdentifier: "plugin")
        XCTAssertThrowsError(try router.route(for: unconfirmed))
    }

    func testOnlyConversionFailuresAreEligibleForNativeRecovery() {
        XCTAssertEqual(router.recovery(for: .rootHideConversion), .nativeFallback)
        XCTAssertEqual(router.recovery(for: .convertedArtifactValidation), .nativeFallback)
        XCTAssertEqual(router.recovery(for: .dpkgExecution), .none)
        XCTAssertEqual(router.recovery(for: .inputInspection), .none)
        XCTAssertEqual(router.recovery(for: .nativeDeployment), .none)
    }

    func testUnknownOrMissingRouteIsRejected() {
        let inspection = PluginInspection(sourceURL: URL(fileURLWithPath: "/tmp/input"),
            kind: .unsupported, route: nil, pluginIdentifier: "input")
        XCTAssertThrowsError(try router.route(for: inspection))
    }
}
