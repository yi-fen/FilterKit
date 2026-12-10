import XCTest
@testable import FilterKitCore

final class ApplicationPluginServiceTests: XCTestCase {
    private func app(_ id: String, kind: ApplicationKind = .user) -> ApplicationDescriptor {
        ApplicationDescriptor(bundleIdentifier: id, displayName: id,
            bundleURL: URL(fileURLWithPath: "/var/containers/Bundle/Application/App.app"), kind: kind)
    }

    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let injection = root.appendingPathComponent("TweakInject")
        let state = root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        let dylib = injection.appendingPathComponent("Example.dylib")
        let plist = injection.appendingPathComponent("Example.plist")
        try Data([1, 2]).write(to: dylib)
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "Name": "Example", "Filter": ["Bundles": ["com.example.first"]]
        ], format: .xml, options: 0)
        try data.write(to: plist)
        return (root, injection, state)
    }

    func testOrdinaryApplicationAssociationCanBeManaged() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let plugins = try service.plugins(for: app("com.example.first"))
        XCTAssertEqual(plugins.count, 1)
        XCTAssertTrue(plugins[0].isFilterKitManaged)
        try service.setExtendedAssociation(true, plugin: plugins[0].fileReference, for: app("com.example.second"))
        XCTAssertTrue(try service.associationSnapshot(for: plugins[0].fileReference)
            .extendedBundleIdentifiers.contains("com.example.second"))
    }

    func testSystemApplicationAssociationIsReadOnly() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let plugins = try service.plugins(for: app("com.example.first", kind: .system))
        XCTAssertEqual(plugins.count, 1)
        XCTAssertFalse(plugins[0].isFilterKitManaged)
        XCTAssertThrowsError(try service.setExtendedAssociation(true, plugin: plugins[0].fileReference,
            for: app("com.example.second", kind: .system)))
    }

    func testSystemApplicationCannotBeAddedAsExtensionAssociation() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let reference = PluginFileReference(identifier: "Example",
            dylibURL: injection.appendingPathComponent("Example.dylib"),
            plistURL: injection.appendingPathComponent("Example.plist"), isFilterKitManaged: false)
        XCTAssertThrowsError(try service.setExtendedAssociation(true, plugin: reference,
            for: app("com.example.system", kind: .system)))
    }

    func testDPKGOwnedPluginCanReceiveExtensionAssociationWithoutChangingFileOwnership() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let reference = PluginFileReference(identifier: "Example",
            dylibURL: injection.appendingPathComponent("Example.dylib"),
            plistURL: injection.appendingPathComponent("Example.plist"),
            isFilterKitManaged: false)
        try service.setExtendedAssociation(true, plugin: reference, for: app("com.example.second"))
        let snapshot = try service.associationSnapshot(for: reference)
        XCTAssertEqual(snapshot.exclusiveBundleIdentifiers, ["com.example.first"])
        XCTAssertEqual(snapshot.extendedBundleIdentifiers, ["com.example.second"])
        XCTAssertFalse(reference.isFilterKitManaged)
    }

    func testApplicationPageUsesSamePlistDrivenInventory() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        XCTAssertEqual(try service.plugins(for: app("com.not.associated")).count, 0)
        XCTAssertEqual(try service.plugins(for: app("com.example.first")).map(\.identifier), ["Example"])
    }
    func testExecutableOnlyFilterCanAssociateAnOrdinaryApplication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let injection = root.appendingPathComponent("TweakInject")
        let appBundle = root.appendingPathComponent("Example.app")
        let state = root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: injection.appendingPathComponent("ExecutableOnly.dylib"))
        let filter = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Executables": ["ExampleExec"]]], format: .xml, options: 0)
        try filter.write(to: injection.appendingPathComponent("ExecutableOnly.plist"))
        let appInfo = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "ExampleExec"], format: .xml, options: 0)
        try appInfo.write(to: appBundle.appendingPathComponent("Info.plist"))
        let application = ApplicationDescriptor(bundleIdentifier: "com.example.exec", displayName: "Example",
            bundleURL: appBundle, kind: .user)
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let plugins = try service.plugins(for: application)
        XCTAssertEqual(plugins.map(\.identifier), ["ExecutableOnly"])
        XCTAssertTrue(plugins[0].isFilterKitManaged)
        XCTAssertTrue(plugins[0].isEnabledForApplication)
        let snapshot = try service.associationSnapshot(for: plugins[0].fileReference)
        XCTAssertEqual(snapshot.exclusiveExecutableNames, ["ExampleExec"])
        try service.setEnabled(false, plugin: plugins[0], for: application)
        XCTAssertFalse(try service.plugins(for: application)[0].isEnabledForApplication)
        try service.setEnabled(true, plugin: plugins[0], for: application)
        XCTAssertTrue(try service.plugins(for: application)[0].isEnabledForApplication)
    }

    func testAddingOriginalAssociationDoesNotCreateRedundantExtensionRecord() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let reference = PluginFileReference(identifier: "Example",
            dylibURL: injection.appendingPathComponent("Example.dylib"),
            plistURL: injection.appendingPathComponent("Example.plist"), isFilterKitManaged: true)
        try service.setExtendedAssociation(true, plugin: reference, for: app("com.example.first"))
        XCTAssertTrue(try service.associationSnapshot(for: reference).extendedBundleIdentifiers.isEmpty)
    }

    func testRepeatedAssociationAddIsIdempotent() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let reference = PluginFileReference(identifier: "Example",
            dylibURL: injection.appendingPathComponent("Example.dylib"),
            plistURL: injection.appendingPathComponent("Example.plist"), isFilterKitManaged: true)
        try service.setExtendedAssociation(true, plugin: reference, for: app("com.example.second"))
        let first = try Data(contentsOf: reference.plistURL)
        try service.setExtendedAssociation(true, plugin: reference, for: app("com.example.second"))
        let second = try Data(contentsOf: reference.plistURL)
        XCTAssertEqual(first, second)
        XCTAssertEqual(try service.associationSnapshot(for: reference).extendedBundleIdentifiers,
                       ["com.example.second"])
    }

    func testInvalidBundleIdentifierIsRejectedBeforeMutation() throws {
        let (root, injection, state) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = ApplicationPluginService(stateDirectory: state, injectionDirectoryURL: injection)
        let reference = PluginFileReference(identifier: "Example",
            dylibURL: injection.appendingPathComponent("Example.dylib"),
            plistURL: injection.appendingPathComponent("Example.plist"), isFilterKitManaged: true)
        XCTAssertThrowsError(try service.setExtendedAssociation(true, plugin: reference,
            for: app("invalid bundle id")))
        XCTAssertTrue(try service.associationSnapshot(for: reference).extendedBundleIdentifiers.isEmpty)
    }

}
