import XCTest
import Foundation
import FilterKitPlatformImplementations

final class SafePluginArchiveReaderTests: XCTestCase {
    private let reader = SafePluginArchiveReader()
    func testDeflatedDylibOnlyArchiveIsAccepted() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "plugin-dylib-only", withExtension: "zip", subdirectory: "Fixtures"))
        let payload = try reader.readPluginArchive(url)
        XCTAssertEqual(payload.dylibFilename, "Widget.dylib")
        XCTAssertNil(payload.plistData)
        XCTAssertEqual(Array(payload.dylibData.prefix(4)), [0xCF,0xFA,0xED,0xFE])
    }
    func testDeflatedMatchingPairIsAccepted() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "plugin-pair", withExtension: "zip", subdirectory: "Fixtures"))
        let payload = try reader.readPluginArchive(url)
        XCTAssertEqual(payload.plistFilename, "Widget.plist")
        XCTAssertNotNil(payload.plistData)
    }
    func testMultiPluginArchiveReturnsAllBasenamePairsAndUnpairedDylib() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "plugin-multi", withExtension: "zip", subdirectory: "Fixtures"))
        let payloads = try reader.readPluginArchives(url)
        XCTAssertEqual(payloads.map(\.dylibFilename), ["PluginA.dylib", "PluginB.dylib", "PluginC.dylib"])
        XCTAssertEqual(payloads[0].plistFilename, "PluginA.plist")
        XCTAssertNil(payloads[1].plistFilename)
        XCTAssertEqual(payloads[2].plistFilename, "PluginC.plist")
    }

    func testStreamingStageWritesPayloadsToDiskWorkspace() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "plugin-multi", withExtension: "zip", subdirectory: "Fixtures"))
        let staged = try reader.stagePluginArchives(url)
        XCTAssertEqual(staged.count, 3)
        let workspace = try XCTUnwrap(staged.first?.workspaceURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertEqual(Array(try Data(contentsOf: staged[0].dylibURL).prefix(4)), [0xCF,0xFA,0xED,0xFE])
        XCTAssertNotNil(staged[0].plistURL)
        XCTAssertNil(staged[1].plistURL)
        XCTAssertNotNil(staged[2].plistURL)
        try FileManager.default.removeItem(at: workspace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
    }

    func testPathTraversalEntryIsRejected() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "plugin-unsafe", withExtension: "zip", subdirectory: "Fixtures"))
        XCTAssertThrowsError(try reader.readPluginArchive(url))
    }
}
