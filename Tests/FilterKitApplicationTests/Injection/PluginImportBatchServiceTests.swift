import XCTest
import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations
import FilterKitApplicationServices

final class PluginImportBatchServiceTests: XCTestCase {
    func testMultiSelectMatchesPlistsByBasenameAndGeneratesMissingFilter() async throws {
        let a = URL(fileURLWithPath: "/tmp/BatchA.dylib")
        let b = URL(fileURLWithPath: "/tmp/BatchB.dylib")
        let bp = URL(fileURLWithPath: "/tmp/BatchB.plist")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.vendor"]]], format: .xml, options: 0)
        let files = BatchFiles(values: [a: macho, b: macho, bp: plist])
        let service = PluginImportBatchService(files: files, deployment: BatchNoDeploy(), packageInstaller: BatchNoPackage(), archiveReader: SafePluginArchiveReader())
        let plan = try await service.inspectBatch([a,bp,b].map { PluginImportRequest(fileURL: $0, targetBundleIdentifier: "com.target") })
        XCTAssertEqual(plan.inspections.map(\.pluginIdentifier), ["BatchA", "BatchB"])
        XCTAssertNotNil(plan.inspections[0].generatedFilterData)
        XCTAssertEqual(plan.inspections[1].generatedFilterData, plist)
    }

    func testZipMultiPluginUsesSameBatchEngineAndGeneratesMissingPlist() async throws {
        let zip = try XCTUnwrap(Bundle.module.url(forResource: "plugin-multi", withExtension: "zip", subdirectory: "Fixtures"))
        let service = PluginImportBatchService(files: BatchFiles(values: [:]), deployment: BatchNoDeploy(), packageInstaller: BatchNoPackage(), archiveReader: SafePluginArchiveReader())
        let plan = try await service.inspectBatch([PluginImportRequest(fileURL: zip, targetBundleIdentifier: "com.selected.app")])
        XCTAssertEqual(plan.inspections.map(\.pluginIdentifier), ["PluginA", "PluginB", "PluginC"])
        let generated = try XCTUnwrap(plan.inspections[1].generatedFilterData)
        let root = try XCTUnwrap(PropertyListSerialization.propertyList(from: generated, options: [], format: nil) as? [String: Any])
        let filter = try XCTUnwrap(root["Filter"] as? [String: Any])
        XCTAssertEqual(filter["Bundles"] as? [String], ["com.selected.app"])
    }

    func testOrphanPlistIsRejected() async throws {
        let a = URL(fileURLWithPath: "/tmp/Only.dylib")
        let orphan = URL(fileURLWithPath: "/tmp/Orphan.plist")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Filter": ["Bundles": ["com.vendor"]]], format: .xml, options: 0)
        let service = PluginImportBatchService(files: BatchFiles(values: [a: macho, orphan: plist]), deployment: BatchNoDeploy(), packageInstaller: BatchNoPackage(), archiveReader: SafePluginArchiveReader())
        do {
            _ = try await service.inspectBatch([a,orphan].map { PluginImportRequest(fileURL: $0, targetBundleIdentifier: "com.target") })
            XCTFail("Expected orphan plist rejection")
        } catch { XCTAssertTrue(error is PluginImportError) }
    }



    func testSharedZIPWorkspaceLivesUntilAllPluginsFinishThenCleansOnce() async throws {
        let zip = try XCTUnwrap(Bundle.module.url(forResource: "plugin-multi", withExtension: "zip", subdirectory: "Fixtures"))
        let service = PluginImportBatchService(files: LocalPluginFileAccess(), deployment: BatchSuccessDeploy(), packageInstaller: BatchNoPackage(), archiveReader: SafePluginArchiveReader())
        let plan = try await service.inspectBatch([PluginImportRequest(fileURL: zip, targetBundleIdentifier: "com.target")])
        let workspace = try XCTUnwrap(plan.inspections.first?.dylibURL?.deletingLastPathComponent())
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        let result = await service.executeBatch(plan)
        XCTAssertEqual(result.succeededCount, 3)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
    }

    func testStandaloneDylibValidationReadsOnlyMachOMagic() async throws {
        let dylib = URL(fileURLWithPath: "/tmp/PrefixOnly.dylib")
        let files = PrefixOnlyBatchFiles(url: dylib, prefix: macho)
        let service = PluginImportBatchService(files: files, deployment: BatchNoDeploy(), packageInstaller: BatchNoPackage(), archiveReader: SafePluginArchiveReader())
        let plan = try await service.inspectBatch([PluginImportRequest(fileURL: dylib, targetBundleIdentifier: "com.target")])
        XCTAssertEqual(plan.inspections.count, 1)
        XCTAssertEqual(plan.inspections[0].pluginIdentifier, "PrefixOnly")
    }

    private var macho: Data { Data([0xCF,0xFA,0xED,0xFE]) }
}

private struct BatchFiles: PluginFileAccessing {
    let values: [URL:Data]
    func read(_ url: URL) throws -> Data {
        if let value = values[url] { return value }
        if FileManager.default.fileExists(atPath: url.path) { return try Data(contentsOf: url) }
        throw PluginImportError.unreadableFile
    }
    func readPrefix(_ url: URL, count: Int) throws -> Data { Data(try read(url).prefix(count)) }
    func fileExists(_ url: URL) -> Bool { values[url] != nil || FileManager.default.fileExists(atPath: url.path) }
    func writeTemporary(_ data: Data, filename: String) throws -> URL { URL(fileURLWithPath: "/tmp/FilterKitImport/\\(UUID().uuidString)/\\(filename)") }
    func removeTemporary(_ url: URL) {}
}
private struct BatchNoDeploy: InjectionDeploymentProviding {
    func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String { throw PluginImportError.unreadableFile }
}
private struct BatchNoPackage: PackageInstalling {
    func installDeb(at url: URL) async throws -> String { throw PluginImportError.packageManagerUnavailable }
}

private struct PrefixOnlyBatchFiles: PluginFileAccessing {
    let url: URL
    let prefix: Data
    func read(_ url: URL) throws -> Data { throw PluginImportError.unreadableFile }
    func readPrefix(_ url: URL, count: Int) throws -> Data {
        guard url == self.url else { throw PluginImportError.unreadableFile }
        return Data(prefix.prefix(count))
    }
    func fileExists(_ url: URL) -> Bool { false }
    func writeTemporary(_ data: Data, filename: String) throws -> URL { throw PluginImportError.unreadableFile }
    func removeTemporary(_ url: URL) {}
}

private struct BatchSuccessDeploy: InjectionDeploymentProviding {
    func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String {
        guard FileManager.default.fileExists(atPath: dylib.path) else { throw PluginImportError.unreadableFile }
        let handle = try FileHandle(forReadingFrom: dylib)
        defer { try? handle.close() }
        guard (try handle.read(upToCount: 4) ?? Data()).count == 4 else { throw PluginImportError.invalidMachO }
        return "verified-test-deployment"
    }
}
