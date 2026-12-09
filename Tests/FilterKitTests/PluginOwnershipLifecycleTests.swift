import XCTest
@testable import FilterKitCore

final class PluginOwnershipLifecycleTests: XCTestCase {
    private func item(_ id: String, owner: PluginOwnership, package: String? = nil) -> PluginInventoryItem {
        let root = URL(fileURLWithPath: "/var/jb/usr/lib/TweakInject")
        let metadata = package.map { DPKGPackageMetadata(identifier: $0, name: "Package", version: "1.0") }
        return PluginInventoryItem(identifier: id, displayName: id,
            dylibURL: root.appendingPathComponent(id + ".dylib"),
            plistURL: root.appendingPathComponent(id + ".plist"),
            ownership: owner, dpkgPackage: metadata)
    }

    func testDpkgComponentAlwaysSelectsPackageScopedUninstall() {
        let first = item("PluginA", owner: .dpkg, package: "example-package")
        let second = item("PluginB", owner: .dpkg, package: "example-package")
        XCTAssertEqual(PluginUninstallationService.decision(for: first),
            .dpkgPackage(identifier: "example-package"))
        XCTAssertEqual(PluginUninstallationService.decision(for: second),
            .dpkgPackage(identifier: "example-package"))
    }

    func testNonDpkgPluginSelectsDirectPairDeletionAfterConfirmation() {
        let plugin = item("NativeOrExternal", owner: .filterKit)
        XCTAssertEqual(PluginUninstallationService.decision(for: plugin),
            .directFiles(identifier: "NativeOrExternal"))
    }
    func testDPKGUninstallDoesNotDependOnOrdinaryAppAssociation() {
        let dpkgPlugin = item("PackagePlugin", owner: .dpkg, package: "example-package")
        XCTAssertTrue(PluginUninstallationService.canUninstall(dpkgPlugin,
            hasOrdinaryUserApplicationAssociation: false))
        let directPlugin = item("DirectPlugin", owner: .filterKit)
        XCTAssertFalse(PluginUninstallationService.canUninstall(directPlugin,
            hasOrdinaryUserApplicationAssociation: false))
        XCTAssertTrue(PluginUninstallationService.canUninstall(directPlugin,
            hasOrdinaryUserApplicationAssociation: true))
    }

}
