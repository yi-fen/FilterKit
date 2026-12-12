import XCTest
@testable import FilterKitCore

final class RootHideConversionEngineTests: XCTestCase {
    func testRejectsNonDebInputBeforeConversion() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("not a deb".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = RootHideConversionEngine()
        XCTAssertThrowsError(try engine.convertIfNeeded(file, environment: .rootHide,
            architecture: "iphoneos-arm64", payloadListing: "./var/jb/Library/TweakInject/test.dylib"))
    }

    func testDiscardNeverDeletesOriginalInput() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("source.deb")
        try Data("source".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        RootHideConversionEngine().discardConvertedArtifact(file, original: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
