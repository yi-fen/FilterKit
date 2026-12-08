import XCTest
import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction
import FilterKitApplicationServices

final class PluginImportServiceTests: XCTestCase {
    func testDylibWithoutPlistGetsTargetScopedFilter() async throws {
        let dylib = URL(fileURLWithPath: "/tmp/TestPlugin.dylib")
        let files = ImportFiles(values: [dylib: Data([0xCF,0xFA,0xED,0xFE])])
        let service = PluginImportService(files: files, deployment: NoDeploy(), packageInstaller: NoPackage(), archiveReader: EmptyArchive())
        let result = try await service.inspect(.init(fileURL: dylib, targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(result.readiness, .readyForDeployment)
        XCTAssertNil(result.filterURL)
        let plist = try XCTUnwrap(result.generatedFilterData)
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.target"])
    }

    func testExistingVendorFilterRulesArePreservedWithoutRewriting() async throws {
        let dylib = URL(fileURLWithPath: "/tmp/TestPlugin.dylib")
        let filterURL = URL(fileURLWithPath: "/tmp/TestPlugin.plist")
        let original = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.other.app"], "Executables": ["Example"]]], format: .xml, options: 0)
        let files = ImportFiles(values: [dylib: Data([0xCF,0xFA,0xED,0xFE]), filterURL: original], existing: [filterURL])
        let service = PluginImportService(files: files, deployment: NoDeploy(), packageInstaller: NoPackage(), archiveReader: EmptyArchive())
        let plan = try await service.inspect(.init(fileURL: dylib, targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(plan.generatedFilterData, original)
        XCTAssertEqual(plan.filterURL, filterURL)
    }

    func testDebIsRoutedToPackageManagerWithoutPayloadCopy() async throws {
        let deb = URL(fileURLWithPath: "/tmp/sample.deb")
        let service = PluginImportService(files: ImportFiles(values: [deb: Data("!<arch>\n".utf8)]), deployment: NoDeploy(), packageInstaller: RecordingPackage(), archiveReader: EmptyArchive())
        let plan = try await service.inspect(.init(fileURL: deb, targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(plan.disposition, .packageManagerInstall)
        let result = await service.execute(plan, targetBundleIdentifier: "com.example.target")
        XCTAssertEqual(result.status, .delegatedToPackageManager)
    }

    func testDylibDeploymentDoesNotClaimSuccessWithoutPrivilegedBackend() async throws {
        let dylib = URL(fileURLWithPath: "/tmp/TestPlugin.dylib")
        let service = PluginImportService(files: ImportFiles(values: [dylib: Data([0xCF,0xFA,0xED,0xFE])]), deployment: NoDeploy(), packageInstaller: NoPackage(), archiveReader: EmptyArchive())
        let plan = try await service.inspect(.init(fileURL: dylib, targetBundleIdentifier: "com.example.target"))
        let result = await service.execute(plan, targetBundleIdentifier: "com.example.target")
        XCTAssertEqual(result.status, .blocked)
        XCTAssertFalse(result.message.localizedCaseInsensitiveContains("deployed successfully"))
    }

    func testZipWithDylibOnlyGeneratesSameBasenameFilter() async throws {
        let zip = URL(fileURLWithPath: "/tmp/plugin.zip")
        let service = PluginImportService(files: ImportFiles(values: [:]), deployment: NoDeploy(),
            packageInstaller: NoPackage(), archiveReader: TestArchive(payload: .init(
                dylibFilename: "Widget.dylib", dylibData: Data([0xCF,0xFA,0xED,0xFE]), plistFilename: nil, plistData: nil)))
        let plan = try await service.inspect(.init(fileURL: zip, targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(plan.kind, .zip)
        XCTAssertEqual(plan.dylibURL?.lastPathComponent, "Widget.dylib")
        XCTAssertNil(plan.filterURL)
        let plist = try XCTUnwrap(plan.generatedFilterData)
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.example.target"])
    }

    func testZipWithPairRequiresMatchingBasenamesAndValidFilter() async throws {
        let zip = URL(fileURLWithPath: "/tmp/plugin.zip")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.example.target"]]], format: .xml, options: 0)
        let service = PluginImportService(files: ImportFiles(values: [:]), deployment: NoDeploy(),
            packageInstaller: NoPackage(), archiveReader: TestArchive(payload: .init(
                dylibFilename: "Widget.dylib", dylibData: Data([0xCF,0xFA,0xED,0xFE]), plistFilename: "Widget.plist", plistData: plist)))
        let plan = try await service.inspect(.init(fileURL: zip, targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(plan.filterURL?.lastPathComponent, "Widget.plist")
        XCTAssertEqual(plan.pluginIdentifier, "Widget")
    }

    func testDefaultPackageManagerFailureDoesNotClaimInstall() async throws {
        let deb = URL(fileURLWithPath: "/tmp/sample.deb")
        let service = PluginImportService(files: ImportFiles(values: [deb: Data("!<arch>\n".utf8)]), deployment: NoDeploy(), packageInstaller: NoPackage(), archiveReader: EmptyArchive())
        let plan = try await service.inspect(.init(fileURL: deb, targetBundleIdentifier: "com.example.target"))
        let result = await service.execute(plan, targetBundleIdentifier: "com.example.target")
        XCTAssertEqual(result.status, .blocked)
        XCTAssertTrue(result.message.contains("packageManagerUnavailable"))
    }

    func testRejectsNonMachOFileNamedDylib() async throws {
        let dylib = URL(fileURLWithPath: "/tmp/fake.dylib")
        let service = PluginImportService(files: ImportFiles(values: [dylib: Data("not macho".utf8)]), deployment: NoDeploy(), packageInstaller: NoPackage(), archiveReader: EmptyArchive())
        do {
            _ = try await service.inspect(.init(fileURL: dylib, targetBundleIdentifier: "com.example.target"))
            XCTFail("Expected Mach-O validation failure")
        } catch let error as PluginImportError {
            XCTAssertEqual(error, .invalidMachO)
        }
    }
}

private struct ImportFiles: PluginFileAccessing {
    let values: [URL: Data]
    var existing: Set<URL> = []
    init(values: [URL: Data], existing: Set<URL> = []) { self.values = values; self.existing = existing }
    func read(_ url: URL) throws -> Data { guard let data = values[url] else { throw PluginImportError.unreadableFile }; return data }
    func fileExists(_ url: URL) -> Bool { existing.contains(url) || values[url] != nil }
    func writeTemporary(_ data: Data, filename: String) throws -> URL { URL(fileURLWithPath: "/tmp/" + filename) }
    func removeTemporary(_ url: URL) {}
}
private struct NoDeploy: InjectionDeploymentProviding {
    func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String { throw PluginImportError.unreadableFile }
}
private struct NoPackage: PackageInstalling {
    func installDeb(at url: URL) async throws -> String { throw PluginImportError.packageManagerUnavailable }
}
private struct RecordingPackage: PackageInstalling {
    func installDeb(at url: URL) async throws -> String { "APT/DPKG accepted request: \(url.lastPathComponent)" }
}

private struct TestArchive: PluginArchiveReading {
    let payload: PluginArchivePayload
    func readPluginArchive(_ url: URL) throws -> PluginArchivePayload { payload }
}

private struct EmptyArchive: PluginArchiveReading {
    func readPluginArchive(_ url: URL) throws -> PluginArchivePayload { throw NSError(domain: "EmptyArchive", code: 1) }
}
