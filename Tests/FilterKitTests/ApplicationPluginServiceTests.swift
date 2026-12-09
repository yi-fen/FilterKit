import XCTest
@testable import FilterKitCore

final class ApplicationPluginServiceTests: XCTestCase {
    func testOnlyExplicitlyAssociatedPluginsAppearAndPerAppToggleCanRestore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        let injection = root.appendingPathComponent("TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = injection.appendingPathComponent("Example.dylib")
        let plist = injection.appendingPathComponent("Example.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let original: [String: Any] = [
            "Name": "Example Tweak", "Version": "1.2.3", "Author": "Test Author",
            "Filter": ["Bundles": ["com.example.target", "com.example.other"], "Executables": ["SpringBoard"]]
        ]
        let originalData = try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
        try originalData.write(to: plist)

        let registry = ManagedPluginRegistry(fileURL: root.appendingPathComponent("managed.json"))
        try registry.registerInstallation(PluginInstallationRecord(identifier: "Example", installedPaths: [dylib.path, plist.path]))
        let service = ApplicationPluginService(registry: registry, stateDirectory: state, injectionDirectoryURL: injection)
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.target", displayName: "Target",
                                        bundleURL: URL(fileURLWithPath: "/Applications/Target.app"), kind: .user)

        var plugins = try service.plugins(for: app)
        XCTAssertEqual(plugins.map(\.identifier), ["Example"])
        XCTAssertTrue(plugins[0].isEnabledForApplication)
        XCTAssertEqual(plugins[0].displayName, "Example Tweak")
        XCTAssertEqual(plugins[0].version, "1.2.3")
        XCTAssertEqual(plugins[0].author, "Test Author")
        XCTAssertEqual(plugins[0].informationStatus, .complete)
        XCTAssertEqual(plugins[0].ownership, .filterKit)

        try service.setEnabled(false, plugin: plugins[0], for: app)
        plugins = try service.plugins(for: app)
        XCTAssertEqual(plugins.count, 1, "Disabled plugin remains listed because its original association is retained")
        XCTAssertFalse(plugins[0].isEnabledForApplication)

        try service.setEnabled(true, plugin: plugins[0], for: app)
        plugins = try service.plugins(for: app)
        XCTAssertTrue(plugins[0].isEnabledForApplication)

        let restored = try Data(contentsOf: plist)
        let restoredRoot = try XCTUnwrap(PropertyListSerialization.propertyList(from: restored, options: [], format: nil) as? [String: Any])
        let restoredFilter = try XCTUnwrap(restoredRoot["Filter"] as? [String: Any])
        XCTAssertEqual(restoredFilter["Executables"] as? [String], ["SpringBoard"])
        XCTAssertEqual(restoredFilter["Bundles"] as? [String], ["com.example.target", "com.example.other"])
    }

    func testUnassociatedPluginIsNotShown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([0x4d, 0x5a]).write(to: root.appendingPathComponent("Other.dylib"))
        let plistData = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.different.app"]]], format: .xml, options: 0)
        try plistData.write(to: root.appendingPathComponent("Other.plist"))

        let app = ApplicationDescriptor(bundleIdentifier: "com.example.target", displayName: "Target",
                                        bundleURL: URL(fileURLWithPath: "/Applications/Target.app"), kind: .user)
        let service = ApplicationPluginService(injectionDirectoryURL: root)
        XCTAssertTrue(try service.plugins(for: app).isEmpty)
    }
    func testExtensionAssociationIsMergedAndVisibleInApplicationDetail() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        let injection = root.appendingPathComponent("TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = injection.appendingPathComponent("Example.dylib")
        let plist = injection.appendingPathComponent("Example.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let original: [String: Any] = ["Filter": ["Bundles": ["com.example.exclusive"], "Executables": ["SpringBoard"]]]
        let originalData = try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
        try originalData.write(to: plist)

        let registry = ManagedPluginRegistry(fileURL: root.appendingPathComponent("managed.json"))
        try registry.registerInstallation(PluginInstallationRecord(identifier: "Example", installedPaths: [dylib.path, plist.path]))
        let service = ApplicationPluginService(registry: registry, stateDirectory: state, injectionDirectoryURL: injection)
        let extendedApp = ApplicationDescriptor(bundleIdentifier: "com.example.extended", displayName: "Extended",
                                                 bundleURL: URL(fileURLWithPath: "/Applications/Extended.app"), kind: .user)
        let exclusiveApp = ApplicationDescriptor(bundleIdentifier: "com.example.exclusive", displayName: "Exclusive",
                                                 bundleURL: URL(fileURLWithPath: "/Applications/Exclusive.app"), kind: .user)

        let initial = try service.plugins(for: extendedApp)
        XCTAssertTrue(initial.isEmpty, "No extension association exists initially")
        let plugin = ApplicationPluginDescriptor(identifier: "Example", dylibURL: dylib, plistURL: plist,
                                                  isEnabledForApplication: true, isFilterKitManaged: true)
        try service.setExtendedAssociation(true, plugin: plugin.fileReference, for: extendedApp)

        let extendedPlugins = try service.plugins(for: extendedApp)
        XCTAssertEqual(extendedPlugins.count, 1)
        XCTAssertEqual(extendedPlugins[0].associationKind, .extended)
        XCTAssertTrue(extendedPlugins[0].isEnabledForApplication)
        XCTAssertEqual(service.extendedBundleIdentifiers(for: plugin.fileReference), ["com.example.extended"])
        let snapshot = try service.associationSnapshot(for: extendedPlugins[0].fileReference)
        XCTAssertEqual(snapshot.exclusiveBundleIdentifiers, ["com.example.exclusive"])
        XCTAssertEqual(snapshot.extendedBundleIdentifiers, ["com.example.extended"])
        XCTAssertEqual(snapshot.allBundleIdentifiers, ["com.example.exclusive", "com.example.extended"])

        let written = try Data(contentsOf: plist)
        let rootObject = try XCTUnwrap(PropertyListSerialization.propertyList(from: written, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(rootObject["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.exclusive", "com.example.extended"])
        XCTAssertEqual(filter["Executables"] as? [String], ["SpringBoard"])

        // Per-app disablement affects only the extension-associated target.
        try service.setEnabled(false, plugin: extendedPlugins[0], for: extendedApp)
        XCTAssertFalse(try XCTUnwrap(service.plugins(for: extendedApp).first).isEnabledForApplication)
        XCTAssertTrue(try XCTUnwrap(service.plugins(for: exclusiveApp).first).isEnabledForApplication)

        // Removing the extension association must not remove the original exclusive association.
        let currentPlugin = try XCTUnwrap(service.plugins(for: extendedApp).first)
        try service.setExtendedAssociation(false, plugin: currentPlugin.fileReference, for: extendedApp)
        XCTAssertTrue(try service.plugins(for: extendedApp).isEmpty)
        XCTAssertEqual(try service.plugins(for: exclusiveApp).map(\.identifier), ["Example"])

        let finalData = try Data(contentsOf: plist)
        let finalRoot = try XCTUnwrap(PropertyListSerialization.propertyList(from: finalData, options: [], format: nil) as? [String: Any])
        let finalFilter = try XCTUnwrap(finalRoot["Filter"] as? [String: Any])
        XCTAssertEqual(finalFilter["Bundles"] as? [String], ["com.example.exclusive"])
        XCTAssertEqual(finalFilter["Executables"] as? [String], ["SpringBoard"])
    }

    func testPlistOnlyArtifactCanExposeReadOnlyAssociationSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist = root.appendingPathComponent("MetadataOnly.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let reference = PluginFileReference(identifier: "MetadataOnly",
                                            dylibURL: root.appendingPathComponent("MetadataOnly.dylib"),
                                            plistURL: plist, isFilterKitManaged: false)
        let snapshot = try ApplicationPluginService(injectionDirectoryURL: root).associationSnapshot(for: reference)
        XCTAssertEqual(snapshot.exclusiveBundleIdentifiers, ["com.example.app"])
        XCTAssertTrue(snapshot.extendedBundleIdentifiers.isEmpty)
    }

    func testExternalPluginCannotReceiveExtensionAssociation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dylib = root.appendingPathComponent("External.dylib")
        let plist = root.appendingPathComponent("External.plist")
        try Data([0x4d, 0x5a]).write(to: dylib)
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.original"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let service = ApplicationPluginService(injectionDirectoryURL: root)
        let app = ApplicationDescriptor(bundleIdentifier: "com.example.extra", displayName: "Extra",
                                        bundleURL: URL(fileURLWithPath: "/Applications/Extra.app"), kind: .user)
        let plugin = ApplicationPluginDescriptor(identifier: "External", dylibURL: dylib, plistURL: plist,
                                                  isEnabledForApplication: false, isFilterKitManaged: false)
        XCTAssertThrowsError(try service.setExtendedAssociation(true, plugin: plugin.fileReference, for: app))
    }

}
