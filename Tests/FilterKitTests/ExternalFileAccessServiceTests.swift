import XCTest
@testable import FilterKitCore

final class ExternalFileAccessServiceTests: XCTestCase {
    func testProvidesSelectedFilesDirectlyWithoutCreatingWorkspaceCopies() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("provider-container", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = source.appendingPathComponent("Example.dylib")
        let plist = source.appendingPathComponent("Example.plist")
        try Data([1, 2, 3, 4]).write(to: dylib)
        try Data([5, 6]).write(to: plist)

        let result = try ExternalFileAccessService().withCoordinatedReads([dylib, plist]) { coordinatedURLs in
            XCTAssertEqual(coordinatedURLs.map(\.lastPathComponent), ["Example.dylib", "Example.plist"])
            XCTAssertEqual(try Data(contentsOf: coordinatedURLs[0]), Data([1, 2, 3, 4]))
            XCTAssertEqual(try Data(contentsOf: coordinatedURLs[1]), Data([5, 6]))
            return coordinatedURLs
        }

        XCTAssertEqual(result, [dylib, plist])
        XCTAssertEqual(try Data(contentsOf: dylib), Data([1, 2, 3, 4]))
        XCTAssertEqual(try Data(contentsOf: plist), Data([5, 6]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted(),
                       ["Example.dylib", "Example.plist"])
    }

    func testRejectsEmptySelection() {
        XCTAssertThrowsError(try ExternalFileAccessService().withCoordinatedReads([]) { $0 })
    }

    func testPropagatesInstallationErrorsFromCoordinatedReadBody() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        XCTAssertThrowsError(try ExternalFileAccessService().withCoordinatedReads([file]) { _ in
            throw PluginInstallError.unsupportedInput
        })
    }
}
