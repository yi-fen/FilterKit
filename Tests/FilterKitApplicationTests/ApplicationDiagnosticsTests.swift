import XCTest
import FilterKitCore

final class ApplicationDiagnosticsTests: XCTestCase {
    func testFieldReadRateIsBoundedAndUsesRawProxyCount() {
        let diagnostics = ApplicationScanDiagnostics(
            rawProxyCount: 10, acceptedCount: 8,
            fieldReads: ApplicationFieldReadCounts(identifier: 9, bundleURL: 8), durationMilliseconds: 12.5)
        XCTAssertEqual(diagnostics.successRate(diagnostics.fieldReads.identifier), 0.9, accuracy: 0.0001)
        XCTAssertEqual(diagnostics.bundleURLSuccessRate, 0.8, accuracy: 0.0001)
        XCTAssertEqual(diagnostics.identifierSuccessRate, 0.9, accuracy: 0.0001)
        XCTAssertEqual(diagnostics.successRate(11), 1.0)
    }

    func testNoProxyInventoryHasZeroFieldRate() {
        XCTAssertEqual(ApplicationScanDiagnostics().successRate(0), 0)
    }

    func testClassificationEvidenceDefaultsToUnknown() {
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.unknown", displayName: "Unknown", bundleURL: nil)
        XCTAssertEqual(app.kind, .unknown)
        XCTAssertEqual(app.classificationEvidence, .insufficientPathEvidence)
    }
}
