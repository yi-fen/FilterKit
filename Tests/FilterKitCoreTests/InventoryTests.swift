import XCTest
@testable import FilterKitCore

final class InventoryTests: XCTestCase {
    func testDpkgStatusParserSupportsFoldedFieldsAndInstalledState() {
        let input = """
        Package: com.example.tweak
        Status: install ok installed
        Version: 1.2.3
        Description: First line
         continuation line

        Package: com.example.removed
        Status: deinstall ok config-files
        Version: 1.0
        """
        let records = DpkgStatusParser.parse(input)
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records[0].isInstalled)
        XCTAssertTrue(records[0].isConfigured)
        XCTAssertEqual(records[0].fields["Description"], "First line\ncontinuation line")
        XCTAssertFalse(records[1].isInstalled)
        let partial = DpkgStatusParser.parse("Package: com.example.partial\nStatus: install ok unpacked\nVersion: 1\n").first!
        XCTAssertTrue(partial.isInstalled)
        XCTAssertFalse(partial.isConfigured)
    }

    func testDpkgScannerGroupsDylibAndFilterPlistUnderWholeDebPackage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("Library/dpkg", isDirectory: true)
        let info = db.appendingPathComponent("info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        let status = """
        Package: com.example.tweakpack
        Status: install ok installed
        Version: 2.4.1
        Architecture: iphoneos-arm64
        Name: Example Tweak Pack
        Maintainer: Example
        Description: Test package

        Package: com.example.lib
        Status: install ok installed
        Version: 1.0
        Name: Ordinary Library
        Description: Not an injection plugin
        """
        try status.write(to: db.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        let list = [
            "/var/jb/Library/MobileSubstrate/DynamicLibraries/Alpha.dylib",
            "/var/jb/Library/MobileSubstrate/DynamicLibraries/Alpha.plist",
            "/var/jb/usr/lib/TweakInject/Beta.dylib",
            "/var/jb/usr/lib/TweakInject/Beta.plist",
            "/var/jb/usr/share/doc/com.example.tweakpack/changelog"
        ].joined(separator: "\n")
        try list.write(to: info.appendingPathComponent("com.example.tweakpack.list"), atomically: true, encoding: .utf8)
        try " /usr/lib/libordinary.dylib\n".write(to: info.appendingPathComponent("com.example.lib.list"), atomically: true, encoding: .utf8)

        let result = DpkgInventoryScanner().scan(databaseDirectories: [db], fileExists: { _ in true })
        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.packages.count, 1)
        let package = try XCTUnwrap(result.packages.first)
        XCTAssertEqual(package.packageIdentifier, "com.example.tweakpack")
        XCTAssertEqual(package.version, "2.4.1")
        XCTAssertEqual(Set(package.components.map(\.kind)), [.dynamicLibrary, .filterPlist, .resource])
        XCTAssertEqual(package.components.filter { $0.kind == .dynamicLibrary }.count, 2)
        XCTAssertEqual(package.components.filter { $0.kind == .filterPlist }.count, 2)
    }

    func testApplicationScannerReadsBundleMetadataFromInfoPlist() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Demo.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.demo",
            "CFBundleDisplayName": "Demo App",
            "CFBundleVersion": "42",
            "CFBundleShortVersionString": "4.2"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appendingPathComponent("Info.plist"))
        let result = ApplicationBundleScanner().scan(bundleRoots: [root])
        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.applications.count, 1)
        XCTAssertEqual(result.applications[0].bundleIdentifier, "com.example.demo")
        XCTAssertEqual(result.applications[0].displayName, "Demo App")
        XCTAssertEqual(result.applications[0].version, "42")
    }

    func testIncompleteScanNeverDeletesPreviouslyDiscoveredInventory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let plugins = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let plugin = Plugin(name: "Installed", packageIdentifier: "com.example.pkg", isInventoryManaged: true)
        try await plugins.upsert(plugin)
        let report = InventoryScanReport(applications: [], packages: [], warnings: ["permission denied"],
            scannedRoots: [], applicationScanComplete: false, packageScanComplete: false)
        _ = try await InventoryReconciliationService().apply(report, applications: apps, plugins: plugins)
        let retained = try await plugins.all()
        XCTAssertEqual(retained.map(\.id), [plugin.id])
    }

    func testInventoryRefreshPreservesPluginUUIDGlobalSwitchAndExtendedRelations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let plugins = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let existing = Plugin(name: "Old Name", isGloballyEnabled: false,
            extendedBundleIdentifiers: ["com.user.extra"], packageIdentifier: "com.example.pkg", isInventoryManaged: true)
        try await plugins.upsert(existing)
        let package = DiscoveredPluginPackage(packageIdentifier: "com.example.pkg", name: "New Name", version: "2.0",
            status: "install ok installed", components: [.init(path: "/var/jb/Library/MobileSubstrate/DynamicLibraries/A.dylib", kind: .dynamicLibrary)],
            isInjectionCandidate: true, databaseRoot: "/var/jb/Library/dpkg")
        let report = InventoryScanReport(applications: [], packages: [package], warnings: [], scannedRoots: [],
            applicationScanComplete: false, packageScanComplete: true)
        _ = try await InventoryReconciliationService().apply(report, applications: apps, plugins: plugins)
        let refreshedValues = try await plugins.all()
        let refreshed = try XCTUnwrap(refreshedValues.first)
        XCTAssertEqual(refreshed.id, existing.id)
        XCTAssertFalse(refreshed.isGloballyEnabled)
        XCTAssertEqual(refreshed.extendedBundleIdentifiers, ["com.user.extra"])
        XCTAssertEqual(refreshed.name, "New Name")
    }

    func testRootHideClassificationRequiresExplicitRootHideAPIProvider() {
        let context = JailbreakPathContextFactory(rootHideJBRoot: { "/random/root" },
            isDirectory: { $0 == "/random/root" },
            isRegularFile: { $0 == "/random/root/basebin/.version-roothide" }).make()
        XCTAssertEqual(context.environment, .rootHide)
        XCTAssertEqual(context.origin, .rootHideJBRootAPI)
        let ambiguous = JailbreakPathContextFactory(librootJBRoot: { "/random/root" },
            isDirectory: { $0 == "/random/root" }).make()
        XCTAssertEqual(ambiguous.environment, .unknown)
    }

    func testLegacyApplicationAndPluginJSONRemainDecodable() throws {
        let appJSON = #"{"bundleIdentifier":"com.example.old","displayName":"Old App"}"#.data(using: .utf8)!
        let pluginJSON = #"{"id":"00000000-0000-0000-0000-000000000001","name":"Old Plugin","isGloballyEnabled":true,"extendedBundleIdentifiers":[]}"#.data(using: .utf8)!
        let app = try JSONDecoder().decode(InstalledApplication.self, from: appJSON)
        let plugin = try JSONDecoder().decode(Plugin.self, from: pluginJSON)
        XCTAssertEqual(app.bundleIdentifier, "com.example.old")
        XCTAssertTrue(app.isManuallyManaged)
        XCTAssertEqual(plugin.name, "Old Plugin")
        XCTAssertTrue(plugin.components.isEmpty)
    }
}

extension InventoryTests {
    func testInjectionScannerKeepsGloballyDisabledFilterPlistDiscoverable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dylib = root.appendingPathComponent("Example.dylib")
        let disabledPlist = root.appendingPathComponent("Example.plist.filterkit-disabled")
        try Data([0x4d, 0x5a]).write(to: dylib)
        try Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.app</string></array></dict></dict></plist>".utf8).write(to: disabledPlist)
        let result = InjectionDirectoryPluginScanner().scan(directories: [root], packages: [])
        XCTAssertEqual(result.plugins.count, 1)
        XCTAssertEqual(result.plugins.first?.plistPath, root.appendingPathComponent("Example.plist").path)
    }

    func testInjectionDirectoryScannerPairsSameBasenameAndLeavesMissingPlistVisible() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["Owned", "Loose", "NoFilter"] {
            try Data([0x01, 0x02]).write(to: root.appendingPathComponent(name + ".dylib"))
        }
        let plist = """
        <?xml version="1.0"?><plist version="1.0"><dict><key>Name</key><string>Loose Tweak</string><key>Filter</key><dict><key>Bundles</key><array><string>com.example.loose</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        try plist.write(to: root.appendingPathComponent("Loose.plist"))
        let ownedPackage = DiscoveredPluginPackage(packageIdentifier: "com.example.owned", name: "Owned Package", version: "1",
            status: "install ok installed", components: [.init(path: root.appendingPathComponent("Owned.dylib").path, kind: .dynamicLibrary)],
            isInjectionCandidate: true, databaseRoot: "/var/jb/Library/dpkg")
        let result = InjectionDirectoryPluginScanner().scan(directories: [root], packages: [ownedPackage])
        XCTAssertEqual(result.plugins.count, 2)
        XCTAssertTrue(result.plugins.contains { $0.displayName == "Loose Tweak" && $0.plistPath != nil && $0.ownership == .unknown })
        XCTAssertTrue(result.plugins.contains { $0.dylibPath.hasSuffix("NoFilter.dylib") && $0.plistPath == nil })
        XCTAssertFalse(result.plugins.contains { $0.dylibPath.hasSuffix("Owned.dylib") }, "DPKG-owned dylib must be represented by its complete DEB package, not a duplicate row")
    }

    func testUninstalledDpkgPackageRetainsItsIdentityAndBothSwitchesForReinstall() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let apps = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let plugins = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let controls = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        var plugin = Plugin(name: "Pack", isGloballyEnabled: false,
            extendedBundleIdentifiers: ["com.example.target"], packageIdentifier: "com.example.pack", isInventoryManaged: true)
        plugin.isInstalled = true
        try await plugins.upsert(plugin)
        try await controls.setEnabled(false, pluginID: plugin.id, bundleIdentifier: "com.example.target")

        let emptyComplete = InventoryScanReport(applications: [], packages: [], warnings: [], scannedRoots: [],
            applicationScanComplete: false, packageScanComplete: true, injectionScanComplete: true)
        let removed = try await InventoryReconciliationService().apply(emptyComplete, applications: apps, plugins: plugins)
        XCTAssertEqual(removed.removedStalePackages, 1)
        var stored = try await plugins.all()
        XCTAssertEqual(stored.count, 1)
        XCTAssertFalse(stored[0].isInstalled)
        XCTAssertFalse(stored[0].isGloballyEnabled)
        XCTAssertEqual(stored[0].extendedBundleIdentifiers, ["com.example.target"])
        let switchAfterRemoval = try await controls.isEnabled(pluginID: plugin.id, bundleIdentifier: "com.example.target")
        XCTAssertFalse(switchAfterRemoval)

        let reinstalled = DiscoveredPluginPackage(packageIdentifier: "com.example.pack", name: "Pack", version: "2",
            status: "install ok installed", components: [.init(path: "/var/jb/usr/lib/TweakInject/Pack.dylib", kind: .dynamicLibrary)],
            isInjectionCandidate: true, databaseRoot: "/var/jb/Library/dpkg")
        let present = InventoryScanReport(applications: [], packages: [reinstalled], warnings: [], scannedRoots: [],
            applicationScanComplete: false, packageScanComplete: true)
        _ = try await InventoryReconciliationService().apply(present, applications: apps, plugins: plugins)
        stored = try await plugins.all()
        XCTAssertEqual(stored[0].id, plugin.id)
        XCTAssertTrue(stored[0].isInstalled)
        XCTAssertFalse(stored[0].isGloballyEnabled)
        let switchAfterReinstall = try await controls.isEnabled(pluginID: plugin.id, bundleIdentifier: "com.example.target")
        XCTAssertFalse(switchAfterReinstall)
    }

    func testRootHideMayBeIdentifiedFromLibrootPathOnlyWithDopamineBaseBinEvidence() {
        let root = "/private/preboot/randomized-jb"
        let detector = FilesystemEnvironmentDetector(rootProvider: { root },
            isRegularFile: { $0 == root + "/basebin/roothidehooks.dylib" || $0 == root + "/basebin/libroothider.dylib" })
        XCTAssertEqual(detector.detect().environment, .rootHide)
        let ambiguous = FilesystemEnvironmentDetector(rootProvider: { root }, isDirectory: { $0 == root })
        XCTAssertEqual(ambiguous.detect().environment, .unknown)
    }
}

extension InventoryTests {
    func testDpkgScannerResolvesMultiArchListAndLogicalJbrootPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("Library/dpkg", isDirectory: true)
        let info = db.appendingPathComponent("info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        let status = """
        Package: com.example.roothide
        Status: install ok installed
        Version: 3.0
        Architecture: iphoneos-arm64e
        Name: RootHide Example
        Description: multiarch package
        """
        try status.write(to: db.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        try "/usr/lib/TweakInject/Example.dylib\n/usr/lib/TweakInject/Example.plist\n".write(
            to: info.appendingPathComponent("com.example.roothide:iphoneos-arm64e.list"), atomically: true, encoding: .utf8)
        let jbroot = root.appendingPathComponent("random-jbroot", isDirectory: true)
        let result = DpkgInventoryScanner().scan(databaseDirectories: [db], jailbreakRoot: jbroot, fileExists: { _ in true })
        XCTAssertTrue(result.complete)
        let package = try XCTUnwrap(result.packages.first)
        XCTAssertEqual(package.packageIdentifier, "com.example.roothide")
        XCTAssertTrue(package.components.contains { $0.path == jbroot.appendingPathComponent("usr/lib/TweakInject/Example.dylib").path })
        XCTAssertTrue(package.components.contains { $0.path == jbroot.appendingPathComponent("usr/lib/TweakInject/Example.plist").path })
    }
}


extension InventoryTests {
    func testRootHidePathTranslatorTakesPrecedenceOverPrefixConcatenation() {
        let root = "/private/var/containers/Bundle/Application/.jbroot-ABC"
        let mapper = JailbreakPackagePathMapper(jailbreakRoot: URL(fileURLWithPath: root),
            rootHidePathTranslator: { path in root + "/resolved" + path })
        XCTAssertEqual(mapper.physicalPath(for: "/usr/lib/TweakInject/A.dylib"),
            root + "/resolved/usr/lib/TweakInject/A.dylib")
        XCTAssertEqual(mapper.physicalPath(for: root + "/usr/lib/TweakInject/A.dylib"),
            root + "/usr/lib/TweakInject/A.dylib")
    }
}


extension InventoryTests {
    func testPartiallyConfiguredDpkgPackageIsInventoriedButNotInjectionReady() {
        let plugin = Plugin(name: "Partial", packageIdentifier: "com.example.partial",
            packageStatus: "install ok unpacked", isInventoryManaged: true)
        XCTAssertTrue(plugin.isInstalled)
        XCTAssertFalse(plugin.isReadyForInjection)
        let configured = Plugin(name: "Ready", packageIdentifier: "com.example.ready",
            packageStatus: "hold ok installed", components: [.init(path: "/var/jb/usr/lib/TweakInject/Ready.dylib", kind: .dynamicLibrary, presence: .present)],
            isInventoryManaged: true)
        XCTAssertTrue(configured.isReadyForInjection)
        let pendingRemoval = Plugin(name: "Pending Removal", packageIdentifier: "com.example.pending",
            packageStatus: "deinstall ok installed",
            components: [.init(path: "/var/jb/usr/lib/TweakInject/Pending.dylib", kind: .dynamicLibrary, presence: .present)],
            isInventoryManaged: true)
        XCTAssertFalse(pendingRemoval.isReadyForInjection)
    }
}

extension InventoryTests {
    func testDpkgOwnedDylibPairsWithMaintainerGeneratedPlistWithoutDuplicatePlugin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dylib = root.appendingPathComponent("Owned.dylib")
        let plistURL = root.appendingPathComponent("Owned.plist")
        try Data([0x01]).write(to: dylib)
        let plist = """
        <?xml version="1.0"?><plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.generated</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        try plist.write(to: plistURL)
        let package = DiscoveredPluginPackage(packageIdentifier: "com.example.owner", name: "Owner", version: "1",
            status: "install ok installed", components: [.init(path: dylib.path, kind: .dynamicLibrary)],
            isInjectionCandidate: true, databaseRoot: "/var/jb/Library/dpkg")
        let result = InjectionDirectoryPluginScanner().scan(directories: [root], packages: [package])
        XCTAssertTrue(result.plugins.isEmpty, "A DPKG-owned dylib must not become a duplicate standalone plugin")
        XCTAssertEqual(result.packageSupplementalComponents["com.example.owner"]?.map(\.path), [plistURL.path])
    }
}

extension InventoryTests {
    func testExecutableAdjacentJbrootLinkIsPathEvidenceButStillNeedsRootHideMarker() {
        let root = "/private/preboot/relocated-jbroot"
        let rootHide = JailbreakPathContextFactory(executableJBRoot: { root },
            isDirectory: { $0 == root },
            isRegularFile: { $0 == root + "/basebin/.version-roothide" }).make()
        XCTAssertEqual(rootHide.environment, .rootHide)
        XCTAssertEqual(rootHide.origin, .executableJBRootLink)

        let ambiguous = JailbreakPathContextFactory(executableJBRoot: { root },
            isDirectory: { $0 == root }).make()
        XCTAssertEqual(ambiguous.environment, .unknown)
        XCTAssertEqual(ambiguous.origin, .executableJBRootLink)
    }
}

extension InventoryTests {
    func testMalformedDpkgStatusIsNotTreatedAsAnEmptyCompleteDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("dpkg", isDirectory: true)
        try FileManager.default.createDirectory(at: db, withIntermediateDirectories: true)
        try "Package: broken.package\nVersion: 1.0\n".write(to: db.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        let result = DpkgInventoryScanner().scan(databaseDirectories: [db])
        XCTAssertFalse(result.complete)
        XCTAssertTrue(result.warnings.contains { $0.contains("Status 字段") || $0.contains("无法解析") })
    }

    func testMissingDpkgInjectionDylibMakesPackageInventoryIncompleteAndNotReady() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = root.appendingPathComponent("dpkg", isDirectory: true)
        let info = db.appendingPathComponent("info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try "Package: com.example.missing\nStatus: install ok installed\nVersion: 1.0\nArchitecture: iphoneos-arm64\n".write(
            to: db.appendingPathComponent("status"), atomically: true, encoding: .utf8)
        try "/var/jb/usr/lib/TweakInject/Missing.dylib\n".write(
            to: info.appendingPathComponent("com.example.missing.list"), atomically: true, encoding: .utf8)
        let result = DpkgInventoryScanner().scan(databaseDirectories: [db], fileExists: { _ in false })
        XCTAssertFalse(result.complete)
        let package = try XCTUnwrap(result.packages.first)
        XCTAssertEqual(package.components.first?.presence, .missing)
        let plugin = Plugin(name: package.name, packageIdentifier: package.packageIdentifier,
            packageStatus: package.status, components: package.components, isInventoryManaged: true)
        XCTAssertFalse(plugin.isReadyForInjection)
    }
}

extension InventoryTests {
    func testDopamineRootHide2IsRecognizedByRoothideHooksMarker() {
        let root = "/private/preboot/dopamine-roothide-2"
        let context = JailbreakPathContextFactory(librootJBRoot: { root },
            isDirectory: { $0 == root },
            isRegularFile: { $0 == root + "/basebin/roothidehooks.dylib" }).make()
        XCTAssertEqual(context.environment, .rootHide)
        XCTAssertEqual(context.evidence.first, "Dopamine RootHide BaseBin hook: \(root)/basebin/roothidehooks.dylib")
    }

    func testDopamineRelocatedRootlessIsRecognizedOnlyWithRootlessHooksAndBootstrapLayout() {
        let root = "/private/preboot/dopamine-rootless-v2"
        let directories = [root, root + "/usr/lib/TweakInject", root + "/etc/apt"]
        let files = [root + "/usr/bin/dpkg", root + "/basebin/rootlesshooks.dylib"]
        let context = JailbreakPathContextFactory(librootJBRoot: { root },
            isDirectory: { directories.contains($0) }, isRegularFile: { files.contains($0) }).make()
        XCTAssertEqual(context.environment, .rootless)

        let ambiguous = JailbreakPathContextFactory(librootJBRoot: { root },
            isDirectory: { directories.contains($0) }, isRegularFile: { $0 == root + "/usr/bin/dpkg" }).make()
        XCTAssertEqual(ambiguous.environment, .unknown)
    }
}
