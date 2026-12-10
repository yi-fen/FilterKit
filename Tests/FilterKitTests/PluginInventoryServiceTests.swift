import XCTest
@testable import FilterKitCore

final class PluginInventoryServiceTests: XCTestCase {
    func testChoicyStylePlistDrivenPairingAndPackageMetadataFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let injection = root.appendingPathComponent("usr/lib/TweakInject")
        let database = root.appendingPathComponent("dpkg")
        let info = database.appendingPathComponent("info")
        try FileManager.default.createDirectory(at: injection, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data([1, 2, 3]).write(to: injection.appendingPathComponent("Packaged.dylib"))
        try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
            .write(to: injection.appendingPathComponent("Packaged.plist"))
        try Data([2, 3, 4]).write(to: injection.appendingPathComponent("PackagedSecond.dylib"))
        try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
            .write(to: injection.appendingPathComponent("PackagedSecond.plist"))
        try Data([4, 5, 6]).write(to: injection.appendingPathComponent("Orphan.dylib"))
        try Data([7, 8, 9]).write(to: injection.appendingPathComponent("Local.dylib"))
        try PropertyListSerialization.data(fromPropertyList: ["Name": "Local Plugin", "Version": "3.2", "Author": "Local Author", "Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
            .write(to: injection.appendingPathComponent("Local.plist"))
        try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
            .write(to: injection.appendingPathComponent("PlistOnly.plist"))

        try "Package: tweak.packaged\nName: Package Display Name\nVersion: 8.1\nAuthor: Package Author\nStatus: install ok installed\n\n"
            .write(to: database.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        try "/var/jb/usr/lib/TweakInject/Packaged.dylib\n/var/jb/usr/lib/TweakInject/PackagedSecond.dylib\n".write(to: info.appendingPathComponent("tweak.packaged.list"), atomically: true, encoding: .utf8)

        let index = DPKGPackageDatabaseIndex(databaseURL: database)
        let result = try PluginInventoryService(injectionDirectoryURL: injection, dpkgIndex: index).scan()
        XCTAssertEqual(result.map(\.identifier), ["Local", "Packaged", "PackagedSecond"])
        let packaged = try XCTUnwrap(result.first { $0.identifier == "Packaged" })
        XCTAssertEqual(packaged.displayName, "Package Display Name")
        XCTAssertEqual(packaged.version, "8.1")
        XCTAssertEqual(packaged.author, "Package Author")
        XCTAssertEqual(packaged.ownership, .dpkg)
        XCTAssertEqual(packaged.dpkgPackage?.identifier, "tweak.packaged")
        let second = try XCTUnwrap(result.first { $0.identifier == "PackagedSecond" })
        XCTAssertEqual(second.dpkgPackage?.identifier, "tweak.packaged")
        let local = try XCTUnwrap(result.first { $0.identifier == "Local" })
        XCTAssertEqual(local.displayName, "Local Plugin")
        XCTAssertEqual(local.version, "3.2")
        XCTAssertEqual(local.author, "Local Author")
        XCTAssertEqual(local.ownership, .filterKit)
    }

    func testMetadataFailureDoesNotHideAValidPairedPlugin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root.appendingPathComponent("Visible.dylib"))
        try Data("not a plist".utf8).write(to: root.appendingPathComponent("Visible.plist"))
        let result = try PluginInventoryService(injectionDirectoryURL: root).scan()
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.displayName, "Visible")
        XCTAssertEqual(result.first?.ownership, .filterKit)
    }
    func testNativePluginsWithSameSingleExclusiveBundleAreGrouped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var plugins: [PluginInventoryItem] = []
        for name in ["First", "Second"] {
            let dylib = root.appendingPathComponent(name + ".dylib")
            let plist = root.appendingPathComponent(name + ".plist")
            try Data([1]).write(to: dylib)
            try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.target"]]], format: .xml, options: 0).write(to: plist)
            plugins.append(PluginInventoryItem(identifier: name, displayName: name,
                dylibURL: dylib, plistURL: plist, ownership: .filterKit))
        }
        let entries = PluginInventoryListEntry.makeEntries(from: plugins)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].nativeGroupBundleIdentifier, "com.example.target")
        XCTAssertEqual(entries[0].components.count, 2)
    }

    func testPackageListEntriesMergeOnlyByPackageIdentifier() throws {
        let root = URL(fileURLWithPath: "/var/jb/usr/lib/TweakInject")
        func plugin(_ id: String, packageID: String, name: String) -> PluginInventoryItem {
            let package = DPKGPackageMetadata(identifier: packageID, name: name, version: "1.0", author: "Same Author")
            return PluginInventoryItem(identifier: id, displayName: id,
                dylibURL: root.appendingPathComponent(id + ".dylib"),
                plistURL: root.appendingPathComponent(id + ".plist"),
                ownership: .dpkg, dpkgPackage: package)
        }
        let entries = PluginInventoryListEntry.makeEntries(from: [
            plugin("A", packageID: "com.example.one", name: "Same Package Name"),
            plugin("B", packageID: "com.example.one", name: "Same Package Name"),
            plugin("C", packageID: "com.example.two", name: "Same Package Name")
        ])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.first(where: { $0.dpkgPackage?.identifier == "com.example.one" })?.components.count, 2)
        XCTAssertEqual(entries.first(where: { $0.dpkgPackage?.identifier == "com.example.two" })?.components.count, 1)
    }

}
