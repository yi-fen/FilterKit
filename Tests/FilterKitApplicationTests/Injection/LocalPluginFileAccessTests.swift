import XCTest
import FilterKitPlatformImplementations

final class LocalPluginFileAccessTests: XCTestCase {
    func testTemporaryFilesUseIsolatedWorkspaceAndCleanupRemovesWorkspace() throws {
        let access = LocalPluginFileAccess()
        let first = try access.writeTemporary(Data([1, 2, 3]), filename: "First.dylib")
        let second = try access.writeTemporary(Data([4, 5, 6]), filename: "Second.dylib")
        XCTAssertNotEqual(first.deletingLastPathComponent(), second.deletingLastPathComponent())
        XCTAssertEqual(try Data(contentsOf: first), Data([1, 2, 3]))
        let workspace = first.deletingLastPathComponent()
        access.removeTemporary(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        access.removeTemporary(second)
    }

    func testTemporaryWriterRejectsPathTraversalFilename() {
        let access = LocalPluginFileAccess()
        XCTAssertThrowsError(try access.writeTemporary(Data(), filename: "../escape.dylib"))
    }
}
