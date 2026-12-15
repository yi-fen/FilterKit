import XCTest
@testable import FilterKitCore

final class FilterKitCoreTests: XCTestCase {
    func testVersionStartsAt005() { XCTAssertEqual(FilterKitVersion.build, "0.0.5"); XCTAssertEqual(FilterKitVersion.revision, "0.0.5-fix2") }

    func testJailbreakFileMutationExecutorWritesOrdinaryWritableFilesWithoutPrivilegeFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("ordinary.plist")
        let payload = Data("safe-write".utf8)
        try JailbreakFileMutationExecutor().write(payload, to: file)
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }

    func testGlobalPluginSwitchMovesAllFilterPlistsOutOfInjectionDiscoveryAndRestoresThem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plist = root.appendingPathComponent("Example.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.app"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let plugin = Plugin(name: "Example", originalFilterFiles: [plist.path])
        let controller = FilterPlistRuntimeController()
        try controller.setPluginEnabled(false, plugin: plugin)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path + ".filterkit-disabled"))
        try controller.setPluginEnabled(true, plugin: plugin)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path + ".filterkit-disabled"))
    }

    func testPerApplicationSwitchRewritesOnlyBundleFilterAndPreservesOriginalBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plist = root.appendingPathComponent("Example.plist")
        let source: [String: Any] = ["Filter": ["Bundles": ["com.example.a", "com.example.b"]], "Name": "Example"]
        let data = try PropertyListSerialization.data(fromPropertyList: source, format: .xml, options: 0)
        try data.write(to: plist)
        let plugin = Plugin(name: "Example", originalFilterFiles: [plist.path])
        let controller = FilterPlistRuntimeController()
        try controller.synchronizeRelations(plugin: plugin, controls: [
            .init(pluginID: plugin.id, bundleIdentifier: "com.example.a", isEnabled: false)
        ])
        let changed = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), options: [], format: nil) as! [String: Any]
        let filter = changed["Filter"] as! [String: Any]
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.b"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path + ".filterkit-original"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plist.path), "APP-level switch must keep the plugin Filter Plist in the injection directory")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path + ".filterkit-disabled"), "APP-level switch must not act like the plugin-wide switch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path + ".filterkit-original.pending"), "No pending sidecar should be left behind")
        XCTAssertEqual(try OriginalFilterRelationParser.bundleIdentifiers(from: Data(contentsOf: URL(fileURLWithPath: plist.path + ".filterkit-original"))), ["com.example.a", "com.example.b"])
        try controller.synchronizeRelations(plugin: plugin, controls: [
            .init(pluginID: plugin.id, bundleIdentifier: "com.example.a", isEnabled: true)
        ])
        let reenabled = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), options: [], format: nil) as! [String: Any]
        XCTAssertEqual((reenabled["Filter"] as! [String: Any])["Bundles"] as? [String], ["com.example.a", "com.example.b"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: plist.path + ".filterkit-disabled"), "Re-enabling one APP relation must not move the plugin Plist")
        try controller.restoreOriginalPlists(plugin: plugin)
        XCTAssertEqual(try Data(contentsOf: plist), data)
    }

    func testFilterBackupRejectsPackageVersionChangeInsteadOfOverwritingUpgradedPlist() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plist = root.appendingPathComponent("Example.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.a"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let controller = FilterPlistRuntimeController()
        let original = Plugin(name: "Example", packageIdentifier: "com.example.tweak", packageVersion: "1.0", components: [
            .init(path: root.appendingPathComponent("Example.dylib").path, kind: .dynamicLibrary, presence: .present),
            .init(path: plist.path, kind: .filterPlist, presence: .present)
        ], originalFilterFiles: [plist.path], isInventoryManaged: true)
        try controller.synchronizeRelations(plugin: original, controls: [])
        var upgraded = original
        upgraded.packageVersion = "2.0"
        XCTAssertThrowsError(try controller.synchronizeRelations(plugin: upgraded, controls: []))
    }

    func testPerApplicationSwitchRejectsFilterPlistsWithOtherMatchCriteria() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let plist = root.appendingPathComponent("Example.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.a"], "Executables": ["Example"]]], format: .xml, options: 0)
        try data.write(to: plist)
        let plugin = Plugin(name: "Example", originalFilterFiles: [plist.path])
        XCTAssertThrowsError(try FilterPlistRuntimeController().synchronizeRelations(plugin: plugin,
            controls: [.init(pluginID: plugin.id, bundleIdentifier: "com.example.a", isEnabled: false)]))
    }

    func testPluginGlobalAndPerApplicationPluginSwitchAreTheOnlyTwoLevels() {
        let plugin = Plugin(name: "Example", isGloballyEnabled: true)
        let appAControl = PluginApplicationControl(pluginID: plugin.id, bundleIdentifier: "com.example.a", isEnabled: true)
        let appBControl = PluginApplicationControl(pluginID: plugin.id, bundleIdentifier: "com.example.b", isEnabled: false)

        XCTAssertTrue(PluginControlPolicy.mayInject(plugin: plugin, applicationBundleIdentifier: "com.example.a", relationControl: appAControl, hasValidRelation: true))
        XCTAssertFalse(PluginControlPolicy.mayInject(plugin: plugin, applicationBundleIdentifier: "com.example.b", relationControl: appBControl, hasValidRelation: true))

        var globallyDisabled = plugin
        globallyDisabled.isGloballyEnabled = false
        XCTAssertFalse(PluginControlPolicy.mayInject(plugin: globallyDisabled, applicationBundleIdentifier: "com.example.a", relationControl: appAControl, hasValidRelation: true))
        XCTAssertFalse(PluginControlPolicy.mayInject(plugin: plugin, applicationBundleIdentifier: "com.example.a", relationControl: appAControl, hasValidRelation: false),
                       "A missing relation blocks injection but is not a third switch")
        XCTAssertFalse(PluginControlPolicy.mayInject(plugin: plugin, applicationBundleIdentifier: "com.example.b", relationControl: appAControl, hasValidRelation: true),
                       "A relation control must belong to the exact APP and plugin")
        var packageRemoved = plugin
        packageRemoved.isInstalled = false
        XCTAssertFalse(PluginControlPolicy.mayInject(plugin: packageRemoved, applicationBundleIdentifier: "com.example.a", relationControl: appAControl, hasValidRelation: true),
                       "An inventory record marked not installed cannot be injected")
    }

    func testRelationControlRepositoryPersistsIndependentAppPluginSwitches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let pluginID = UUID()
        let defaultA = try await repository.isEnabled(pluginID: pluginID, bundleIdentifier: "com.example.a")
        XCTAssertTrue(defaultA)
        try await repository.setEnabled(false, pluginID: pluginID, bundleIdentifier: "com.example.a")
        try await repository.setEnabled(true, pluginID: pluginID, bundleIdentifier: "com.example.b")
        let stateA = try await repository.isEnabled(pluginID: pluginID, bundleIdentifier: "com.example.a")
        let stateB = try await repository.isEnabled(pluginID: pluginID, bundleIdentifier: "com.example.b")
        XCTAssertFalse(stateA)
        XCTAssertTrue(stateB)
    }

    func testFourProductTabsRemainStable() {
        XCTAssertEqual(MainTab.allCases.map(\.rawValue), ["应用", "插件", "插件源", "设置"])
    }

    func testOriginalPlistAndExtendedRelationsRemainSeparate() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key>
        <array><string>com.vendor.original</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Demo", originalFilter: plist,
                            extendedBundleIdentifiers: ["com.user.extended"])
        let relations = try OriginalFilterRelationParser.relations(for: plugin)
        XCTAssertTrue(relations.contains(.init(pluginID: plugin.id,
            bundleIdentifier: "com.vendor.original", origin: .originalPlist)))
        XCTAssertTrue(relations.contains(.init(pluginID: plugin.id,
            bundleIdentifier: "com.user.extended", origin: .extended)))
        XCTAssertEqual(plugin.originalFilter, plist, "Parsing must not mutate source plist bytes")
    }

    func testRepositoriesPersistAndUpsertByStableIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plugins = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let plugin = Plugin(name: "Persisted")
        try await plugins.upsert(plugin)
        let loadedPlugins = try await plugins.all()
        XCTAssertEqual(loadedPlugins, [plugin])

        let apps = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let app = InstalledApplication(bundleIdentifier: "com.example.app", displayName: "Example")
        try await apps.upsert(app)
        let loadedApps = try await apps.all()
        XCTAssertEqual(loadedApps, [app])
    }


    func testPluginSourceRepositoryPersistsAndUpdates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = PluginSourceRepository(fileURL: directory.appendingPathComponent("sources.json"))
        let source = PluginSource(name: "Example", baseURL: URL(string: "https://example.com/")!)
        try await repository.upsert(source)
        let firstRead = try await repository.all()
        XCTAssertEqual(firstRead, [source])
        var disabled = source; disabled.isEnabled = false
        try await repository.upsert(disabled)
        let secondRead = try await repository.all()
        XCTAssertEqual(secondRead, [disabled])
        try await repository.remove(id: source.id)
        let finalRead = try await repository.all()
        XCTAssertTrue(finalRead.isEmpty)
    }

    func testPluginApplicationRelationsAreQueryableInBothDirections() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key>
        <array><string>com.example.original</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Demo", originalFilter: plist, extendedBundleIdentifiers: ["com.example.extended"])
        let originalApp = InstalledApplication(bundleIdentifier: "com.example.original", displayName: "Original")
        let extendedApp = InstalledApplication(bundleIdentifier: "com.example.extended", displayName: "Extended")
        XCTAssertEqual(PluginRelationQuery.plugins(for: originalApp, from: [plugin]), [plugin])
        XCTAssertEqual(Set(PluginRelationQuery.applications(for: plugin, from: [originalApp, extendedApp]).map(\.bundleIdentifier)),
                       ["com.example.original", "com.example.extended"])
    }

    func testEnvironmentDetectorRequiresSpecificRootHideEvidence() {
        let detector = FilesystemEnvironmentDetector(
            rootHideRootProvider: { "/random/jbroot" },
            isRegularFile: { $0 == "/random/jbroot/basebin/.version-roothide" }
        )
        XCTAssertEqual(detector.detect().environment, .rootHide)
    }

    func testEnvironmentDetectorRequiresCompleteRootlessLayout() {
        let detector = FilesystemEnvironmentDetector(
            rootProvider: { "/var/jb" },
            isDirectory: { ["/var/jb/usr/lib/TweakInject", "/var/jb/etc/apt"].contains($0) },
            isRegularFile: { $0 == "/var/jb/usr/bin/dpkg" },
            isSymbolicLink: { _ in false }
        )
        XCTAssertEqual(detector.detect().environment, .rootless)
    }

    func testEnvironmentDetectorDoesNotClassifyGenericPaths() {
        let detector = FilesystemEnvironmentDetector()
        XCTAssertEqual(detector.detect().environment, .unknown)
    }


    func testAuditDetectsOrphanStaleDuplicateAndMissingControls() throws {
        let valid = Plugin(name: "Valid", extendedBundleIdentifiers: ["com.example.app"])
        let orphanID = UUID()
        let controls = [
            PluginApplicationControl(pluginID: valid.id, bundleIdentifier: "com.example.app", isEnabled: false),
            PluginApplicationControl(pluginID: valid.id, bundleIdentifier: "com.example.app", isEnabled: true),
            PluginApplicationControl(pluginID: valid.id, bundleIdentifier: "com.example.removed", isEnabled: false),
            PluginApplicationControl(pluginID: orphanID, bundleIdentifier: "com.example.app", isEnabled: false)
        ]
        let report = PluginRelationControlAuditor.audit(plugins: [valid], controls: controls)
        XCTAssertEqual(report.totalControls, 4)
        XCTAssertEqual(report.duplicateControlRows, 1)
        XCTAssertEqual(report.orphanPluginControls, 1)
        XCTAssertEqual(report.staleRelationControls, 1)
        XCTAssertEqual(report.missingControlRows, 0)
        XCTAssertFalse(report.isClean)
    }

    func testRepairRemovesOrphansAndDuplicatesButPreservesFirstSwitchValue() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plugin = Plugin(name: "Valid", extendedBundleIdentifiers: ["com.example.app"])
        let orphan = PluginApplicationControl(pluginID: UUID(), bundleIdentifier: "com.example.app", isEnabled: false)
        let first = PluginApplicationControl(pluginID: plugin.id, bundleIdentifier: "com.example.app", isEnabled: false)
        let duplicate = PluginApplicationControl(pluginID: plugin.id, bundleIdentifier: "com.example.app", isEnabled: true)
        let stale = PluginApplicationControl(pluginID: plugin.id, bundleIdentifier: "com.example.old", isEnabled: false)
        // Seed legacy/corrupt rows directly to model pre-audit persisted data.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        try encoder.encode([orphan, first, duplicate, stale]).write(to: directory.appendingPathComponent("controls.json"))
        let report = try await PluginRelationControlAuditor.repair(plugins: [plugin], repository: repository)
        XCTAssertEqual(report.removedRows, 3)
        let remaining = try await repository.all()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertFalse(remaining[0].isEnabled, "First persisted state wins; repair must not flip a user's switch")
    }

    func testRelationControlServiceRejectsNonexistentRelations() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let controlRepo = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plugin = Plugin(name: "Only one", extendedBundleIdentifiers: ["com.example.allowed"])
        try await pluginRepo.upsert(plugin)
        let service = PluginRelationControlService(plugins: pluginRepo, controls: controlRepo)
        do {
            try await service.setEnabled(false, pluginID: plugin.id, bundleIdentifier: "com.example.not-related")
            XCTFail("Expected relationNotFound")
        } catch let error as PluginRelationControlError {
            XCTAssertEqual(error, .relationNotFound)
        }
        let storedControls = try await controlRepo.all()
        XCTAssertTrue(storedControls.isEmpty)
    }

    func testLifecyclePluginRecordRemovalCleansAllItsControlsOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let appRepo = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let controlRepo = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let first = Plugin(name: "Remove", extendedBundleIdentifiers: ["com.example.a", "com.example.b"])
        let second = Plugin(name: "Keep", extendedBundleIdentifiers: ["com.example.a"])
        try await pluginRepo.upsert(first); try await pluginRepo.upsert(second)
        try await controlRepo.setEnabled(false, pluginID: first.id, bundleIdentifier: "com.example.a")
        try await controlRepo.setEnabled(false, pluginID: first.id, bundleIdentifier: "com.example.b")
        try await controlRepo.setEnabled(false, pluginID: second.id, bundleIdentifier: "com.example.a")
        let lifecycle = PluginRelationLifecycleService(plugins: pluginRepo, applications: appRepo, controls: controlRepo)
        try await lifecycle.removePluginRecord(id: first.id)
        let remainingPlugins = try await pluginRepo.all()
        XCTAssertEqual(remainingPlugins.map(\.id), [second.id])
        let remaining = try await controlRepo.all()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.pluginID, second.id)
    }

    func testRemovingExtendedRelationCleansOnlyItsSwitchAndKeepsOriginalRelation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let appRepo = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let controlRepo = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.original</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Relations", originalFilter: plist,
                            extendedBundleIdentifiers: ["com.example.original", "com.example.extra"])
        try await pluginRepo.upsert(plugin)
        try await controlRepo.setEnabled(false, pluginID: plugin.id, bundleIdentifier: "com.example.original")
        try await controlRepo.setEnabled(false, pluginID: plugin.id, bundleIdentifier: "com.example.extra")
        let lifecycle = PluginRelationLifecycleService(plugins: pluginRepo, applications: appRepo, controls: controlRepo)
        try await lifecycle.replaceExtendedRelations(pluginID: plugin.id, with: [])
        let remaining = try await controlRepo.all()
        XCTAssertEqual(remaining.map(\.bundleIdentifier), ["com.example.original"])
        XCTAssertFalse(remaining[0].isEnabled)
    }

    func testBundleIdentifierValidationRejectsWhitespaceAndMalformedValues() {
        XCTAssertTrue(PluginRelationControlAuditor.isValidBundleIdentifier("com.example.app"))
        XCTAssertFalse(PluginRelationControlAuditor.isValidBundleIdentifier(" com.example.app"))
        XCTAssertFalse(PluginRelationControlAuditor.isValidBundleIdentifier("com..example"))
        XCTAssertFalse(PluginRelationControlAuditor.isValidBundleIdentifier("com.example_bad"))
        XCTAssertFalse(PluginRelationControlAuditor.isValidBundleIdentifier(""))
    }


    func testSameBundleInOriginalAndExtendedSourcesUsesOneControlKey() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.same</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Dual provenance", originalFilter: plist,
                            extendedBundleIdentifiers: ["com.example.same"])
        let relations = try OriginalFilterRelationParser.relations(for: plugin)
        XCTAssertEqual(relations.count, 2, "Both origins remain visible as provenance")
        let keys = Set(relations.map { PluginApplicationControl.key(pluginID: $0.pluginID,
                                                                       bundleIdentifier: $0.bundleIdentifier) })
        XCTAssertEqual(keys.count, 1, "One APP↔plugin pair must have exactly one switch identity")
    }

    func testMalformedOriginalPlistDoesNotEraseValidExtendedRelationDuringAudit() {
        let plugin = Plugin(name: "Malformed source", originalFilter: Data("not a plist".utf8),
                            extendedBundleIdentifiers: ["com.example.extended"])
        let relations = OriginalFilterRelationParser.relationsBestEffort(for: plugin)
        XCTAssertTrue(relations.contains { $0.bundleIdentifier == "com.example.extended" && $0.origin == .extended })
        let report = PluginRelationControlAuditor.audit(plugins: [plugin], controls: [])
        XCTAssertEqual(report.missingControlRows, 1)
    }

    func testRemovingOneApplicationCleansOnlyItsPairControls() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let appRepo = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let controlRepo = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plugin = Plugin(name: "Shared", extendedBundleIdentifiers: ["com.example.a", "com.example.b"])
        try await pluginRepo.upsert(plugin)
        try await appRepo.upsert(.init(bundleIdentifier: "com.example.a", displayName: "A"))
        try await appRepo.upsert(.init(bundleIdentifier: "com.example.b", displayName: "B"))
        try await controlRepo.setEnabled(false, pluginID: plugin.id, bundleIdentifier: "com.example.a")
        try await controlRepo.setEnabled(true, pluginID: plugin.id, bundleIdentifier: "com.example.b")
        let lifecycle = PluginRelationLifecycleService(plugins: pluginRepo, applications: appRepo, controls: controlRepo)
        try await lifecycle.removeApplication(bundleIdentifier: "com.example.a")
        let remaining = try await controlRepo.all()
        XCTAssertEqual(remaining.map(\.bundleIdentifier), ["com.example.b"])
        XCTAssertTrue(remaining[0].isEnabled)
    }

    func testInjectionDecisionServiceConsumesExactlyTheTwoPersistedSwitches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let appRepo = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let controls = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.app</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Decision", originalFilter: plist)
        let app = InstalledApplication(bundleIdentifier: "com.example.app", displayName: "Example")
        try await pluginRepo.upsert(plugin)
        try await appRepo.upsert(app)
        let service = PluginInjectionDecisionService(plugins: pluginRepo, applications: appRepo, controls: controls)

        let defaultDecision = try await service.shouldInject(pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        XCTAssertTrue(defaultDecision, "Missing APP↔plugin control row defaults to ON")
        try await controls.setEnabled(false, pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        let appDisabledDecision = try await service.shouldInject(pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        XCTAssertFalse(appDisabledDecision)
        try await controls.setEnabled(true, pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        var disabled = plugin
        disabled.isGloballyEnabled = false
        try await pluginRepo.upsert(disabled)
        let globallyDisabledDecision = try await service.shouldInject(pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        let missingAppDecision = try await service.shouldInject(pluginID: plugin.id, bundleIdentifier: "com.example.missing")
        XCTAssertFalse(globallyDisabledDecision)
        XCTAssertFalse(missingAppDecision)
    }

    func testApplicationPluginProjectionKeepsExtendedRelationWhenOriginalPlistIsMalformed() {
        let plugin = Plugin(name: "Broken source", originalFilter: Data("invalid".utf8),
                            extendedBundleIdentifiers: ["com.example.visible"])
        let app = InstalledApplication(bundleIdentifier: "com.example.visible", displayName: "Visible")
        XCTAssertEqual(PluginRelationQuery.plugins(for: app, from: [plugin]).map(\.id), [plugin.id])
        XCTAssertEqual(PluginRelationQuery.applications(for: plugin, from: [app]).map(\.bundleIdentifier), [app.bundleIdentifier])
    }

    func testPolicyGatedExecutorBlocksDownstreamWhenEitherSwitchIsOff() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pluginRepo = PluginRepository(fileURL: directory.appendingPathComponent("plugins.json"))
        let appRepo = ApplicationRepository(fileURL: directory.appendingPathComponent("apps.json"))
        let controls = PluginApplicationControlRepository(fileURL: directory.appendingPathComponent("controls.json"))
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Filter</key><dict><key>Bundles</key><array><string>com.example.gated</string></array></dict></dict></plist>
        """.data(using: .utf8)!
        let plugin = Plugin(name: "Gated", originalFilter: plist)
        let app = InstalledApplication(bundleIdentifier: "com.example.gated", displayName: "Gated")
        try await pluginRepo.upsert(plugin)
        try await appRepo.upsert(app)
        let decisions = PluginInjectionDecisionService(plugins: pluginRepo, applications: appRepo, controls: controls)
        let downstream = GateProbeExecutor()
        let gated = PolicyGatedInjectionExecutor(decisions: decisions, downstream: downstream)

        try await gated.validate(plugin: plugin, application: app)
        let allowedForwardCount = await downstream.validationCount()
        XCTAssertEqual(allowedForwardCount, 1)
        try await controls.setEnabled(false, pluginID: plugin.id, bundleIdentifier: app.bundleIdentifier)
        do {
            try await gated.validate(plugin: plugin, application: app)
            XCTFail("Expected policy gate to block disabled APP↔plugin pair")
        } catch let error as InjectionExecutionError {
            XCTAssertEqual(error, .blockedByPolicy)
        }
        let finalForwardCount = await downstream.validationCount()
        XCTAssertEqual(finalForwardCount, 1, "Blocked requests must not reach platform adapter")
    }

}

private actor GateProbeExecutor: InjectionExecuting {
    private var count = 0
    func validate(plugin: Plugin, application: InstalledApplication) async throws { count += 1 }
    func validationCount() -> Int { count }
}


extension FilterKitCoreTests {
    func testBundleIdentifierMatchingIsCaseInsensitiveAndUsesOneControlKey() {
        let pluginID = UUID()
        let lower = PluginApplicationControl.key(pluginID: pluginID, bundleIdentifier: "com.example.app")
        let upper = PluginApplicationControl.key(pluginID: pluginID, bundleIdentifier: "COM.EXAMPLE.APP")
        XCTAssertEqual(lower, upper)
        let plugin = Plugin(name: "Case", extendedBundleIdentifiers: ["COM.EXAMPLE.APP"])
        let app = InstalledApplication(bundleIdentifier: "com.example.app", displayName: "App")
        XCTAssertEqual(PluginRelationQuery.plugins(for: app, from: [plugin]).map(\.id), [plugin.id])
    }
}


extension FilterKitCoreTests {
    func testFilesystemDetectorRecognizesDopamineRelocatedRootlessAndRootHide2Markers() {
        let root = "/private/preboot/dopamine-rootless"
        let directories = [root + "/usr/lib/TweakInject", root + "/etc/apt"]
        let files = [root + "/usr/bin/dpkg", root + "/basebin/rootlesshooks.dylib"]
        let rootless = FilesystemEnvironmentDetector(rootProvider: { root },
            isDirectory: { directories.contains($0) }, isRegularFile: { files.contains($0) })
        XCTAssertEqual(rootless.detect().environment, .rootless)

        let roothide = FilesystemEnvironmentDetector(rootHideRootProvider: { root },
            isRegularFile: { $0 == root + "/basebin/roothidehooks.dylib" })
        XCTAssertEqual(roothide.detect().environment, .rootHide)
    }
}
