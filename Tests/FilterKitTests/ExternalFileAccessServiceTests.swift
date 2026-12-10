import XCTest
@testable import FilterKitCore

final class ExternalFileAccessServiceTests: XCTestCase {
    func testCreatesPrivateSnapshotsWithoutWritingToProviderDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("provider-container", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = source.appendingPathComponent("Example.dylib")
        let plist = source.appendingPathComponent("Example.plist")
        let dylibData = Data(repeating: 0xA5, count: 2 * 1024 * 1024 + 17)
        let plistData = Data([5, 6, 7])
        try dylibData.write(to: dylib)
        try plistData.write(to: plist)

        var snapshotURLs: [URL] = []
        let result = try ExternalFileAccessService().withLocalSnapshots([dylib, plist]) { localURLs in
            snapshotURLs = localURLs
            XCTAssertEqual(localURLs.map(\.lastPathComponent), ["Example.dylib", "Example.plist"])
            XCTAssertTrue(localURLs.allSatisfy { $0.deletingLastPathComponent().lastPathComponent.hasPrefix("FilterKit-Import-") })
            XCTAssertEqual(try Data(contentsOf: localURLs[0]), dylibData)
            XCTAssertEqual(try Data(contentsOf: localURLs[1]), plistData)
            return localURLs.map(\.path)
        }

        XCTAssertEqual(result, snapshotURLs.map(\.path))
        XCTAssertTrue(snapshotURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try Data(contentsOf: dylib), dylibData)
        XCTAssertEqual(try Data(contentsOf: plist), plistData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted(),
                       ["Example.dylib", "Example.plist"])
    }

    func testRejectsDuplicateBasenamesFromDifferentContainers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let firstDirectory = root.appendingPathComponent("one", isDirectory: true)
        let secondDirectory = root.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = firstDirectory.appendingPathComponent("Plugin.dylib")
        let second = secondDirectory.appendingPathComponent("plugin.dylib")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)

        XCTAssertThrowsError(try ExternalFileAccessService().withLocalSnapshots([first, second]) { $0 })
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(try Data(contentsOf: second), Data([2]))
    }

    func testRejectsEmptySelection() {
        XCTAssertThrowsError(try ExternalFileAccessService().withCoordinatedReads([]) { $0 })
        XCTAssertThrowsError(try ExternalFileAccessService().withLocalSnapshots([]) { $0 })
    }

    func testPropagatesInstallationErrorsAndCleansSnapshotWorkspace() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dylib")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var snapshot: URL?

        XCTAssertThrowsError(try ExternalFileAccessService().withLocalSnapshots([file]) { localURLs in
            snapshot = localURLs.first
            throw PluginInstallError.unsupportedInput
        })
        XCTAssertNotNil(snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot!.path))
    }

    func testPropagatesCoordinatedReadBodyErrors() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertThrowsError(try ExternalFileAccessService().withCoordinatedReads([file]) { _ in
            throw PluginInstallError.unsupportedInput
        })
    }
}
