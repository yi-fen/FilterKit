import XCTest
@testable import FilterKitCore

final class PluginInventoryServiceTests: XCTestCase {
    func testScansCurrentDylibPlistPairsAndReadsOptionalMetadata() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = root.appendingPathComponent("Example.dylib")
        let plist = root.appendingPathComponent("Example.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let object: [String: Any] = [
            "Name": "Example Tweak",
            "Version": "1.2.3",
            "Author": "FilterKit Test",
            "Filter": ["Bundles": ["com.example.app"]]
        ]
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0).write(to: plist)

        let service = PluginInventoryService(injectionDirectoryURL: root)
        let result = try service.scan()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].identifier, "Example")
        XCTAssertEqual(result[0].displayName, "Example Tweak")
        XCTAssertEqual(result[0].version, "1.2.3")
        XCTAssertEqual(result[0].author, "FilterKit Test")
        XCTAssertEqual(result[0].dylibURL, dylib)
        XCTAssertEqual(result[0].plistURL, plist)
    }

    func testSurfacesUnpairedAndInvalidDylibsWithInformationStatus() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data([0x4d, 0x5a]).write(to: root.appendingPathComponent("Unpaired.dylib"))
        try PropertyListSerialization.data(fromPropertyList: ["Name": "Invalid"], format: .xml, options: 0)
            .write(to: root.appendingPathComponent("Invalid.plist"))
        try Data([0x4d, 0x5a]).write(to: root.appendingPathComponent("Invalid.dylib"))

        let result = try PluginInventoryService(injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.first(where: { $0.identifier == "Unpaired" })?.informationStatus, .autoCompletable)
        XCTAssertEqual(result.first(where: { $0.identifier == "Invalid" })?.informationStatus, .invalid)
        XCTAssertEqual(result.first(where: { $0.identifier == "Invalid" })?.ownership, .externalOrUnknown)
    }

    func testScansPlistOnlyArtifactAsMissingDylibDiagnostic() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = root.appendingPathComponent("OnlyMetadata.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let result = try PluginInventoryService(injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].identifier, "OnlyMetadata")
        XCTAssertEqual(result[0].informationStatus, .missingDylib)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result[0].dylibURL.path))
    }

    func testScannerPairsMultiDotBasenamesUsingOnlyFinalExtension() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = root.appendingPathComponent("Example.Helper.dylib")
        let plist = root.appendingPathComponent("Example.Helper.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let result = try PluginInventoryService(injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.map(\.identifier), ["Example.Helper"])
        XCTAssertEqual(result[0].informationStatus, .complete)
    }

    func testMalformedFilterFieldTypesAreNotMarkedComplete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0x4d, 0x5a]).write(to: root.appendingPathComponent("BadFilter.dylib"))
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": "not-an-array"]], format: .xml, options: 0)
        try data.write(to: root.appendingPathComponent("BadFilter.plist"))
        let result = try PluginInventoryService(injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.first?.informationStatus, .invalid)
    }

    func testFilterWithoutBundlesCanStillHaveExtensionAssociation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        let injection = root.appendingPathComponent("TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = injection.appendingPathComponent("ExecutableOnly.dylib")
        let plist = injection.appendingPathComponent("ExecutableOnly.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let original = try PropertyListSerialization.data(
            fromPropertyList: ["Filter": ["Executables": ["SpringBoard"]]], format: .xml, options: 0)
        try original.write(to: plist)

        let registry = ManagedPluginRegistry(fileURL: root.appendingPathComponent("managed.json"))
        try registry.register(identifier: "ExecutableOnly", dylibPath: dylib.path, plistPath: plist.path)
        let service = ApplicationPluginService(registry: registry, stateDirectory: state, injectionDirectoryURL: injection)
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.extra", displayName: "Extra",
                                        bundleURL: URL(fileURLWithPath: "/Applications/Extra.app"), kind: .user)
        let reference = PluginFileReference(identifier: "ExecutableOnly", dylibURL: dylib,
                                            plistURL: plist, isFilterKitManaged: true)
        try service.setExtendedAssociation(true, plugin: reference, for: app)
        XCTAssertEqual(try service.plugins(for: app).map(\.identifier), ["ExecutableOnly"])
        let rootObject = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(rootObject["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Executables"] as? [String], ["SpringBoard"])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.extra"])
    }
}


final class PluginInstallationRecordTests: XCTestCase {
    func testInstallationRecordPersistsBackendOwnershipAndInformationSeparately() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ManagedPluginRegistry(fileURL: directory.appendingPathComponent("managed.json"))
        let record = PluginInstallationRecord(identifier: "tweak.example", source: .applicationsManual,
            inputKind: .dylib, informationStatus: .autoCompletable, backend: .native,
            ownership: .filterKit, installedPaths: ["/var/jb/usr/lib/TweakInject/tweak.example.dylib",
                                                    "/var/jb/usr/lib/TweakInject/tweak.example.plist"])
        try registry.registerInstallation(record)
        let restored = try XCTUnwrap(registry.installationRecord(identifier: "tweak.example"))
        XCTAssertEqual(restored.informationStatus, .autoCompletable)
        XCTAssertEqual(restored.backend, .native)
        XCTAssertEqual(restored.ownership, .filterKit)
        XCTAssertEqual(restored.recordState, .complete)
    }

    func testRecordedDpkgOwnershipSurvivesQueryFailureAndOverridesStaleNativeRegistry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = root.appendingPathComponent("Owned.dylib")
        let plist = root.appendingPathComponent("Owned.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let plistData = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
        try plistData.write(to: plist)
        let registry = ManagedPluginRegistry(fileURL: root.appendingPathComponent("managed.json"))
        try registry.register(identifier: "Owned", dylibPath: dylib.path, plistPath: plist.path)
        try registry.registerInstallation(PluginInstallationRecord(identifier: "tweak.owner", source: .applicationsManual,
            inputKind: .deb, informationStatus: .unknown, backend: .dpkg, ownership: .dpkg,
            packageIdentifier: "tweak.owner", packageVersion: "3.0", installedPaths: [dylib.path, plist.path]))

        let result = try PluginInventoryService(registry: registry, injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.first?.ownership, .dpkg)
        XCTAssertFalse(result.first?.isFilterKitManaged ?? true)
        XCTAssertEqual(result.first?.dpkgPackage?.identifier, "tweak.owner")
    }

    func testOneDpkgPackageCanBeAssociatedWithMultiplePluginRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = ManagedPluginRegistry(fileURL: directory.appendingPathComponent("managed.json"))
        for name in ["PluginA", "PluginB"] {
            try registry.registerInstallation(PluginInstallationRecord(identifier: name, source: .pluginSources,
                inputKind: .deb, informationStatus: .unknown, backend: .dpkg, ownership: .dpkg,
                packageIdentifier: "tweak.bundle", packageVersion: "1.0"))
        }
        XCTAssertEqual(registry.installationRecords(packageIdentifier: "tweak.bundle").count, 2)
    }
}
