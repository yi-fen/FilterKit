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

    func testExtractsConfirmedIncompletePluginDebArMembersWithoutDPKG() throws {
        func arMember(_ name: String, _ payload: Data) -> Data {
            let nameField = String((name + "/").prefix(16)).padding(toLength: 16, withPad: " ", startingAt: 0)
            let header = nameField + "0".padding(toLength: 12, withPad: " ", startingAt: 0)
                + "0".padding(toLength: 6, withPad: " ", startingAt: 0)
                + "0".padding(toLength: 6, withPad: " ", startingAt: 0)
                + "100644".padding(toLength: 8, withPad: " ", startingAt: 0)
                + String(payload.count).padding(toLength: 10, withPad: " ", startingAt: 0) + "`\n"
            var member = Data(header.utf8)
            member.append(payload)
            if payload.count % 2 == 1 { member.append(0x0A) }
            return member
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let deb = root.appendingPathComponent("plugin.deb")
        let dylibBytes = Data([0xCF, 0xFA, 0xED, 0xFE, 1, 2, 3, 4])
        let plistBytes = try PropertyListSerialization.data(
            fromPropertyList: ["Filter": ["Bundles": ["com.example.target"]]],
            format: .xml, options: 0)
        var archive = Data("!<arch>\n".utf8)
        archive.append(arMember("Demo.dylib", dylibBytes))
        archive.append(arMember("Demo.plist", plistBytes))
        try archive.write(to: deb)

        let report = try DebianPackageIntegrityEngine().inspect(deb)
        XCTAssertEqual(report.classification, .incompletePluginDeb)

        let extracted = try DPKGInstaller().extractIncompletePluginDebComponents(from: deb)
        defer { try? FileManager.default.removeItem(at: extracted.workspaceURL) }
        XCTAssertEqual(extracted.components.count, 1)
        XCTAssertEqual(try Data(contentsOf: extracted.components[0].dylibURL), dylibBytes)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(extracted.components[0].plistURL)), plistBytes)
    }

}
