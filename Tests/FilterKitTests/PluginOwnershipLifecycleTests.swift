import XCTest
@testable import FilterKitCore

final class PluginOwnershipLifecycleTests: XCTestCase {
    private func item(_ id: String, owner: PluginOwnership, package: String? = nil) -> PluginInventoryItem {
        PluginInventoryItem(identifier: id, displayName: id,
            dylibURL: URL(fileURLWithPath: "/var/jb/usr/lib/TweakInject/\(id).dylib"),
            plistURL: URL(fileURLWithPath: "/var/jb/usr/lib/TweakInject/\(id).plist"),
            fileSize: 1, modifiedAt: nil, version: nil, author: nil,
            isFilterKitManaged: owner == .filterKit, ownership: owner,
            dpkgPackage: package.map { DPKGPackageMetadata(identifier: $0, version: "1.0") })
    }

    func testRepeatedInstallationRecordReplacesOldReceiptInsteadOfDuplicating() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ManagedPluginRegistry(fileURL: root.appendingPathComponent("managed.json"))
        let old = PluginInstallationRecord(identifier: "demo",
            installedPaths: ["/old/demo.dylib", "/old/demo.plist"])
        let current = PluginInstallationRecord(identifier: "demo",
            installedPaths: ["/new/demo.dylib", "/new/demo.plist"])
        try registry.registerInstallation(old)
        try registry.registerInstallation(current)
        XCTAssertEqual(registry.allInstallationRecords().count, 1)
        XCTAssertEqual(registry.installationRecord(identifier: "demo")?.installedPaths, current.installedPaths)
    }

    func testOneDebWithMultiplePluginsBlocksSingleComponentUninstall() {
        let first = item("PluginA", owner: .dpkg, package: "example-package")
        let second = item("PluginB", owner: .dpkg, package: "example-package")
        let decision = PluginUninstallationService.decision(for: first, inventory: [first, second])
        XCTAssertEqual(decision, .blocked(.sharedDPKGPackage("example-package", ["PluginA", "PluginB"])))
    }

    func testInventoryGroupsMultipleComponentsUnderOneDPKGPackage() {
        let first = item("PluginA", owner: .dpkg, package: "example-package")
        let second = item("PluginB", owner: .dpkg, package: "example-package")
        let native = item("Native", owner: .filterKit)
        let groups = PluginInventoryGroup.grouped([first, second, native])
        let packageGroups = groups.filter { $0.kind == .dpkgPackage }
        XCTAssertEqual(packageGroups.count, 1)
        XCTAssertEqual(packageGroups[0].id, "dpkg:example-package")
        XCTAssertEqual(Set(packageGroups[0].components.map(\.identifier)), Set(["PluginA", "PluginB"]))
        XCTAssertEqual(groups.filter { $0.kind == .native }.count, 1)
        XCTAssertFalse(groups.contains { $0.components.contains(where: { $0.identifier == "Native" }) && $0.kind == .dpkgPackage })
    }

    func testSinglePluginDpkgPackageUsesPackageUninstall() {
        let plugin = item("PluginA", owner: .dpkg, package: "example-package")
        XCTAssertEqual(PluginUninstallationService.decision(for: plugin, inventory: [plugin]),
                       .dpkgPackage(identifier: "example-package"))
    }

    func testUnknownOwnershipNeverGetsNativeOrDpkgUninstall() {
        let plugin = item("Unknown", owner: .externalOrUnknown)
        XCTAssertEqual(PluginUninstallationService.decision(for: plugin, inventory: [plugin]),
                       .blocked(.ownershipUnknown))
    }

    func testNativeOwnershipSelectsNativeUninstall() {
        let plugin = item("Native", owner: .filterKit)
        XCTAssertEqual(PluginUninstallationService.decision(for: plugin, inventory: [plugin]),
                       .native(identifier: "Native"))
    }
}
