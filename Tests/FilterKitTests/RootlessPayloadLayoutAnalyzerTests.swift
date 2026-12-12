import XCTest
@testable import FilterKitCore

final class RootlessPayloadLayoutAnalyzerTests: XCTestCase {
    private let analyzer = RootlessPayloadLayoutAnalyzer()

    func testRecognizesStandardVarJBPayload() {
        let listing = """
        drwxr-xr-x root/root 0 2026-01-01 00:00 ./var/
        drwxr-xr-x root/root 0 2026-01-01 00:00 ./var/jb/
        -rw-r--r-- root/root 128 2026-01-01 00:00 ./var/jb/Library/MobileSubstrate/DynamicLibraries/Test.dylib
        """
        let result = analyzer.analyze(payloadListing: listing)
        XCTAssertEqual(result.layout, .standardVarJB)
        XCTAssertEqual(result.rootFilesystemPaths, [])
        XCTAssertTrue(result.containsRootlessPayload)
    }

    func testRecognizesRootFilesystemOnlyAndDoesNotGuessRootless() {
        let listing = "-rw-r--r-- root/root 128 2026-01-01 00:00 ./Library/MobileSubstrate/DynamicLibraries/Test.dylib"
        let result = analyzer.analyze(payloadListing: listing)
        XCTAssertEqual(result.layout, .rootFilesystemOnly)
        XCTAssertFalse(result.containsRootlessPayload)
    }

    func testRecognizesMixedPayload() {
        let listing = """
        -rw-r--r-- root/root 128 2026-01-01 00:00 ./var/jb/Library/Test.dylib
        -rw-r--r-- root/root 128 2026-01-01 00:00 ./Library/PreferenceBundles/Test.bundle/Info.plist
        """
        XCTAssertEqual(analyzer.analyze(payloadListing: listing).layout, .mixedVarJBAndRootFilesystem)
    }

    func testRecognizesMetadataOnlyAndUnrecognizedSeparately() {
        XCTAssertEqual(analyzer.analyze(payloadListing: "  \n").layout, .metadataOnly)
        XCTAssertEqual(analyzer.analyze(payloadListing: "not a dpkg-deb listing").layout, .emptyOrUnrecognized)
    }

    func testPreservesSpacesInPayloadNames() {
        let listing = "-rw-r--r-- root/root 128 2026-01-01 00:00 ./var/jb/Library/Test Plugin.dylib"
        let result = analyzer.analyze(payloadListing: listing)
        XCTAssertEqual(result.layout, .standardVarJB)
        XCTAssertEqual(result.payloadPaths.first, "/var/jb/Library/Test Plugin.dylib")
    }

    func testRejectsTraversalPathFromClassification() {
        let listing = "-rw-r--r-- root/root 128 2026-01-01 00:00 ./var/jb/../../Library/Evil.dylib"
        XCTAssertEqual(analyzer.analyze(payloadListing: listing).layout, .emptyOrUnrecognized)
    }

    func testRootHideConvertsOnlyPureRootlessArm64CompleteDebLayout() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64", payloadLayout: .standardVarJB), .convert)
    }

    func testRootHideRootFilesystemOnlyArm64PassesThroughToDPKG() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64", payloadLayout: .rootFilesystemOnly), .passThrough)
    }

    func testMixedPayloadIsNotConverted() {
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
            architecture: "iphoneos-arm64", payloadLayout: .mixedVarJBAndRootFilesystem), .passThrough)
    }

    func testOtherArchitecturesAndEnvironmentsPassThrough() {
        for architecture in ["iphoneos-arm64e", "all", "iphoneos-arm"] {
            XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootHide,
                architecture: architecture, payloadLayout: .standardVarJB), .passThrough)
        }
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootless,
            architecture: "iphoneos-arm64", payloadLayout: .standardVarJB), .passThrough)
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .rootful,
            architecture: "iphoneos-arm64", payloadLayout: .standardVarJB), .passThrough)
        XCTAssertEqual(RootHideDebConversionDecision.evaluate(environment: .unknown,
            architecture: "iphoneos-arm64", payloadLayout: .standardVarJB), .passThrough)
    }
}
