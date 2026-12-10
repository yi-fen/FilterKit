import XCTest
@testable import FilterKitCore

final class PluginInspectorTests: XCTestCase {
    func testDylibWithoutPlistGeneratesTargetScopedFilter() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dylib = directory.appendingPathComponent("Demo.dylib")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: dylib)
        let inspection = try PluginInspector().inspect(dylib, targetBundleIdentifier: "com.example.target")
        XCTAssertEqual(inspection.kind, .dylib)
        XCTAssertEqual(inspection.route, .nativeFiles)
        let plist = try XCTUnwrap(inspection.generatedPlist)
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.target"])
        XCTAssertEqual(root["Name"] as? String, "Demo")
        let filterKit = try XCTUnwrap(root["FilterKit"] as? [String: Any])
        XCTAssertEqual(filterKit["Managed"] as? Bool, true)
        XCTAssertEqual(filterKit["InstallationType"] as? String, "Native")
        XCTAssertEqual(filterKit["OriginalPlist"] as? Bool, false)
        XCTAssertEqual(filterKit["TargetBundleIdentifier"] as? String, "com.example.target")
        XCTAssertEqual(filterKit["Identifier"] as? String, "com.filterkit.native.com.example.target.demo")
    }

    func testDebMustHaveArMagic() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".deb")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("!<arch>\n".utf8).write(to: file)
        let inspection = try PluginInspector().inspect(file)
        XCTAssertEqual(inspection.kind, .deb)
        XCTAssertEqual(inspection.route, .dpkg)
    }

    func testZipPairIsStagedAndRecognized() throws {
        let archive = Bundle.module.url(forResource: "plugin-pair", withExtension: "zip", subdirectory: "Fixtures")!
        let staged = try ZIPPluginStager().stage(archive)
        defer { try? FileManager.default.removeItem(at: staged.workspaceURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.dylibURL.path))
        XCTAssertNotNil(staged.plistURL)
        let inspection = try PluginInspector().inspect(archive, targetBundleIdentifier: "com.example.target")
        defer { if let workspace = inspection.workspaceURL { try? FileManager.default.removeItem(at: workspace) } }
        XCTAssertEqual(inspection.kind, .zip)
        XCTAssertEqual(inspection.route, .nativeFiles)
        XCTAssertEqual(inspection.pluginIdentifier, "Demo")
    }

    func testProviderSnapshotCanBeInspectedAndInstalledThroughLocalZIPPath() throws {
        let sourceArchive = Bundle.module.url(forResource: "multi-plugin", withExtension: "zip", subdirectory: "Fixtures")!
        let providerDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: providerDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: providerDirectory) }
        let providerArchive = providerDirectory.appendingPathComponent("爱奇艺-Plugins-20261210-133524.zip")
        try FileManager.default.copyItem(at: sourceArchive, to: providerArchive)

        var snapshotPath: String?
        try ExternalFileAccessService().withLocalSnapshots([providerArchive]) { localURLs in
            snapshotPath = localURLs[0].path
            let inspections = try PluginInspector().inspectAll(
                localURLs[0], targetBundleIdentifier: "com.example.target"
            )
            defer { for item in inspections { if let workspace = item.workspaceURL { try? FileManager.default.removeItem(at: workspace) } } }
            XCTAssertEqual(inspections.count, 1)
            XCTAssertEqual(inspections[0].additionalComponents.count, 1)
            XCTAssertEqual(inspections[0].pluginIdentifier, "Alpha")
        }
        XCTAssertNotNil(snapshotPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotPath!))
        XCTAssertTrue(FileManager.default.fileExists(atPath: providerArchive.path))
    }

    func testZIPCanContainMultipleDylibAndPlistPairs() throws {
        let archive = Bundle.module.url(forResource: "multi-plugin", withExtension: "zip", subdirectory: "Fixtures")!
        let staged = try ZIPPluginStager().stage(archive)
        defer { try? FileManager.default.removeItem(at: staged.workspaceURL) }
        XCTAssertEqual(staged.components.count, 2)
        let inspections = try PluginInspector().inspectAll(archive)
        defer { for item in inspections { if let workspace = item.workspaceURL { try? FileManager.default.removeItem(at: workspace) } } }
        XCTAssertEqual(inspections.count, 1)
        XCTAssertEqual(inspections[0].pluginIdentifier, "Alpha")
        XCTAssertEqual(inspections[0].additionalComponents.map(\.pluginIdentifier), ["Beta"])
        XCTAssertEqual(inspections[0].additionalComponents.count, 1)
    }

    func testDylibWithExistingPlistDoesNotRequireTargetBundleIdentifier() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dylib = directory.appendingPathComponent("Existing.dylib")
        let plist = directory.appendingPathComponent("Existing.plist")
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: dylib)
        let plistData = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.original"]]], format: .xml, options: 0)
        try plistData.write(to: plist)
        let inspection = try PluginInspector().inspect(dylib)
        XCTAssertEqual(inspection.plistURL, plist)
        XCTAssertEqual(inspection.generatedPlist, plistData)
    }

    func testBatchSelectionPairsMultipleDylibsAndPlistsOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var selected: [URL] = []
        for name in ["First", "Second"] {
            let dylib = directory.appendingPathComponent(name + ".dylib")
            let plist = directory.appendingPathComponent(name + ".plist")
            try Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0]).write(to: dylib)
            let plistData = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.\(name.lowercased())"]]], format: .xml, options: 0)
            try plistData.write(to: plist)
            selected.append(contentsOf: [dylib, plist])
        }

        // The host has no jailbreak injection directory, so each unique pair returns
        // one expected deployment failure. A duplicate plist result would increase count.
        let results = PluginInstallationService().install(selected)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0.status == .failed })
    }

    func testInvalidDylibIsRejected() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".dylib")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not-macho".utf8).write(to: file)
        XCTAssertThrowsError(try PluginInspector().inspect(file, targetBundleIdentifier: "com.example.target"))
    }
    func testZIPSupportsNestedDirectoriesReadmeAndDataDescriptor() throws {
        let archive = Bundle.module.url(forResource: "nested-data-descriptor", withExtension: "zip", subdirectory: "Fixtures")!
        let staged = try ZIPPluginStager().stage(archive)
        defer { try? FileManager.default.removeItem(at: staged.workspaceURL) }
        XCTAssertEqual(staged.components.count, 1)
        let component = try XCTUnwrap(staged.components.first)
        XCTAssertEqual(component.dylibURL.lastPathComponent, "PluginA.dylib")
        XCTAssertEqual(component.dylibURL.deletingLastPathComponent().lastPathComponent, "Example")
        XCTAssertEqual(component.plistURL?.lastPathComponent, "PluginA.plist")
        XCTAssertTrue(FileManager.default.fileExists(atPath: component.dylibURL.path))
        let inspections = try PluginInspector().inspectAll(archive, targetBundleIdentifier: "com.example.target")
        defer { for item in inspections { if let workspace = item.workspaceURL { try? FileManager.default.removeItem(at: workspace) } } }
        XCTAssertEqual(inspections.count, 1)
        XCTAssertEqual(inspections[0].kind, .zip)
        XCTAssertEqual(inspections[0].additionalComponents.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.workspaceURL.appendingPathComponent("README.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.workspaceURL.appendingPathComponent("__MACOSX").path))
    }

    func testZIPIgnoresOrphanPlistAndNonPluginFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("orphan.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        // Build this fixture with the system ZIP utility when available; skip on hosts
        // without it because the data-descriptor fixture above already tests parsing.
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/zip") else { throw XCTSkip("zip utility unavailable") }
        let source = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0]).write(to: source.appendingPathComponent("Only.dylib"))
        try Data("orphan".utf8).write(to: source.appendingPathComponent("Orphan.plist"))
        try Data("readme".utf8).write(to: source.appendingPathComponent("README.txt"))
        process.currentDirectoryURL = source
        process.arguments = ["-q", archive.path, "Only.dylib", "Orphan.plist", "README.txt"]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let staged = try ZIPPluginStager().stage(archive)
        defer { try? FileManager.default.removeItem(at: staged.workspaceURL) }
        XCTAssertEqual(staged.components.count, 1)
        XCTAssertNil(staged.components[0].plistURL)
    }

}
