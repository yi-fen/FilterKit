import XCTest
@testable import FilterKitCore

final class RootFileWriterTests: XCTestCase {
    func testReplaceAtomicallyUpdatesAppPrivateConfigurationFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let destination = root.appendingPathComponent("AdSkip.plist")
        try Data("old".utf8).write(to: destination)
        let replacement = Data("new-configuration".utf8)

        try RootFileWriter().replace(replacement, at: destination)

        XCTAssertEqual(try Data(contentsOf: destination), replacement)
    }
}
