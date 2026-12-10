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


    func testReusesDebAlreadyInsideAuthorizedTemporaryWorkspace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("already-staged.deb")
        try Data("!<arch>\n".utf8).write(to: source)

        let staged = try DPKGInstaller.stageDebForPrivilegedProcess(source, temporaryDirectory: FileManager.default.temporaryDirectory)
        XCTAssertEqual(staged.standardizedFileURL, source.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testRejectsNonRegularDEBInput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try DPKGInstaller.stageDebForPrivilegedProcess(root))
    }
    func testCompleteDebArchiveMagicIsValidated() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".deb")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("!<arch>\n".utf8).write(to: file)
        XCTAssertNoThrow(try DPKGInstaller.validateArArchive(file))
        try Data("not a deb".utf8).write(to: file)
        XCTAssertThrowsError(try DPKGInstaller.validateArArchive(file))
    }

    func testPayloadPathParserRecognizesRootlessJailbreakLayout() {
        let listing = """
        drwxr-xr-x root/root 0 2026-12-10 00:00 ./var/jb/usr/lib/TweakInject/
        -rwxr-xr-x root/root 123 2026-12-10 00:00 ./var/jb/usr/lib/TweakInject/Demo.dylib
        -rw-r--r-- root/root 80 2026-12-10 00:00 ./var/jb/Library/MobileSubstrate/DynamicLibraries/Demo.plist
        """
        let paths = DPKGInstaller.parsePayloadPaths(listing)
        XCTAssertTrue(paths.contains("/var/jb/usr/lib/TweakInject/Demo.dylib"))
        XCTAssertTrue(paths.contains("/var/jb/Library/MobileSubstrate/DynamicLibraries/Demo.plist"))
    }

}
