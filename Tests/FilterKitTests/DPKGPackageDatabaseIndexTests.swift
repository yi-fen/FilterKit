import XCTest
@testable import FilterKitCore

final class DPKGPackageDatabaseIndexTests: XCTestCase {
    func testResolvesDylibOwnerFromPackageListUsingLogicalRootlessPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = root.appendingPathComponent("dpkg")
        let info = database.appendingPathComponent("info")
        let injection = root.appendingPathComponent("jbroot/usr/lib/TweakInject")
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = injection.appendingPathComponent("Example.dylib")
        try Data([1, 2, 3]).write(to: dylib)
        try """
        Package: tweak.example
        Name: Example Tweak
        Version: 2.4.1
        Author: Example Author
        Architecture: iphoneos-arm64
        Status: install ok installed

        """.write(to: database.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        try "/var/jb/usr/lib/TweakInject/Example.dylib\n/var/jb/usr/lib/TweakInject/Example.plist\n"
            .write(to: info.appendingPathComponent("tweak.example.list"), atomically: true, encoding: .utf8)

        let directory = InjectionDirectory(path: injection.path, logicalPath: "/usr/lib/TweakInject",
            canonicalPath: injection.path, environment: .rootless)
        let package = DPKGPackageDatabaseIndex(databaseURL: database)
            .packageOwning(dylibURL: dylib, directory: directory)
        XCTAssertEqual(package?.identifier, "tweak.example")
        XCTAssertEqual(package?.name, "Example Tweak")
        XCTAssertEqual(package?.version, "2.4.1")
        XCTAssertEqual(package?.author, "Example Author")
    }

    func testDoesNotClaimUninstalledOrAmbiguousPackages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = root.appendingPathComponent("dpkg")
        let info = database.appendingPathComponent("info")
        let injection = root.appendingPathComponent("usr/lib/TweakInject")
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = injection.appendingPathComponent("Example.dylib")
        try Data([1]).write(to: dylib)
        try "Package: tweak.example\nVersion: 1\nStatus: deinstall ok config-files\n\n"
            .write(to: database.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        try "/usr/lib/TweakInject/Example.dylib\n".write(to: info.appendingPathComponent("tweak.example.list"), atomically: true, encoding: .utf8)
        let directory = InjectionDirectory(path: injection.path, logicalPath: "/usr/lib/TweakInject",
            canonicalPath: injection.path, environment: .rootless)
        XCTAssertNil(DPKGPackageDatabaseIndex(databaseURL: database).packageOwning(dylibURL: dylib, directory: directory))
    }
    func testArchitectureSuffixedListFilesKeepOnePackageIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = root.appendingPathComponent("dpkg")
        let info = database.appendingPathComponent("info")
        let injection = root.appendingPathComponent("usr/lib/TweakInject")
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = injection.appendingPathComponent("Example.dylib")
        try Data([1]).write(to: dylib)
        try "Package: tweak.example\nName: Example\nVersion: 1\nArchitecture: iphoneos-arm64\nStatus: install ok installed\n\n"
            .write(to: database.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        let listedPath = "/usr/lib/TweakInject/Example.dylib\n"
        try listedPath.write(to: info.appendingPathComponent("tweak.example.list"), atomically: true, encoding: .utf8)
        try listedPath.write(to: info.appendingPathComponent("tweak.example:iphoneos-arm64.list"), atomically: true, encoding: .utf8)
        let directory = InjectionDirectory(path: injection.path, logicalPath: "/usr/lib/TweakInject",
            canonicalPath: injection.path, environment: .rootless)
        let package = DPKGPackageDatabaseIndex(databaseURL: database)
            .packageOwning(dylibURL: dylib, directory: directory)
        XCTAssertEqual(package?.identifier, "tweak.example")
    }

}
