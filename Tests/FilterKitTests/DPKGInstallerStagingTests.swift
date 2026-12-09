import XCTest
@testable import FilterKitCore

final class DPKGInstallerStagingTests: XCTestCase {
    func testStagesPickerDEBIntoLocalTemporaryDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = root.appendingPathComponent("package with spaces.deb")
        let contents = Data([0x21, 0x3c, 0x61, 0x72, 0x63, 0x68, 0x3e, 0x0a])
        try contents.write(to: source)
        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let staged = try DPKGInstaller.stageDebForPrivilegedProcess(source, temporaryDirectory: staging)
        XCTAssertNotEqual(staged, source)
        XCTAssertTrue(staged.lastPathComponent.hasSuffix("package with spaces.deb"))
        XCTAssertEqual(try Data(contentsOf: staged), contents)
    }

    func testRejectsNonRegularDEBInput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try DPKGInstaller.stageDebForPrivilegedProcess(root))
    }
}
