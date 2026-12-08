import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

private struct AlwaysUnownedProvider: DpkgFileOwnershipProviding {
    func ownership(of absolutePath: String) async -> DeploymentFileOwnership { .unowned }
}
private struct AllowAuthorizedRequest: PluginPairWorkerRequestAuthorizing {
    func authorize(_ request: PluginPairWorkerRequest) async -> Bool { true }
}
private struct DenyAuthorizedRequest: PluginPairWorkerRequestAuthorizing {
    func authorize(_ request: PluginPairWorkerRequest) async -> Bool { false }
}
private struct PackageOwnedProvider: DpkgFileOwnershipProviding {
    func ownership(of absolutePath: String) async -> DeploymentFileOwnership { .ownedByPackage("com.example.foreign") }
}

final class DescriptorRelativePluginPairWorkerTests: XCTestCase {
    func testPreparePublishVerifyAndRollbackPair() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let staging = base.appendingPathComponent("staging", isDirectory: true)
        let destination = root.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let dylib = staging.appendingPathComponent("Example.dylib")
        let plist = staging.appendingPathComponent("Example.plist")
        try Data("dylib-payload".utf8).write(to: dylib)
        try Data("plist-payload".utf8).write(to: plist)

        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .preparePair,
            environment: "rootless", deploymentRoot: root.path, dylibFilename: "Example.dylib",
            plistFilename: "Example.plist", stagedDylibPath: dylib.path, stagedPlistPath: plist.path,
            destinationDirectory: destination.path)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root, ownershipProvider: AlwaysUnownedProvider(), requestAuthorizer: AllowAuthorizedRequest())
        let prepared = try await worker.perform(request)
        let published = try await worker.perform(copy(request, operation: .publishPair))
        let verified = try await worker.perform(copy(request, operation: .verifyPair))
        let rolledBack = try await worker.perform(copy(request, operation: .rollbackPair))
        XCTAssertEqual(prepared, "prepared")
        XCTAssertEqual(published, "published")
        XCTAssertEqual(verified, "verified")
        XCTAssertEqual(rolledBack, "rolledBack")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Example.dylib").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Example.plist").path))
    }

    func testWorkerNeverOverwritesExistingDestination() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let staging = base.appendingPathComponent("staging", isDirectory: true)
        let destination = root.appendingPathComponent("inject", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let dylib = staging.appendingPathComponent("Example.dylib")
        let plist = staging.appendingPathComponent("Example.plist")
        try Data("new dylib".utf8).write(to: dylib)
        try Data("new plist".utf8).write(to: plist)
        try Data("foreign file".utf8).write(to: destination.appendingPathComponent("Example.dylib"))
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .publishPair,
            environment: "rootless", deploymentRoot: root.path, dylibFilename: "Example.dylib",
            plistFilename: "Example.plist", stagedDylibPath: dylib.path, stagedPlistPath: plist.path,
            destinationDirectory: destination.path)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root, ownershipProvider: AlwaysUnownedProvider(), requestAuthorizer: AllowAuthorizedRequest())
        do { _ = try await worker.perform(request); XCTFail("must refuse existing destination") }
        catch { XCTAssertEqual(error as? DescriptorRelativeWorkerError, .destinationExists) }
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("Example.dylib"), encoding: .utf8), "foreign file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Example.plist").path))
    }

    func testWorkerRejectsSymlinkInDestinationTraversal() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        let staging = base.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("inject"), withDestinationURL: outside)
        defer { try? FileManager.default.removeItem(at: base) }
        let dylib = staging.appendingPathComponent("Example.dylib")
        let plist = staging.appendingPathComponent("Example.plist")
        try Data("d".utf8).write(to: dylib); try Data("p".utf8).write(to: plist)
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .preparePair,
            environment: "rootless", deploymentRoot: root.path, dylibFilename: "Example.dylib",
            plistFilename: "Example.plist", stagedDylibPath: dylib.path, stagedPlistPath: plist.path,
            destinationDirectory: root.appendingPathComponent("inject").path)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root, ownershipProvider: AlwaysUnownedProvider(), requestAuthorizer: AllowAuthorizedRequest())
        do { _ = try await worker.perform(request); XCTFail("must reject symlink component") }
        catch {
            guard let error = error as? DescriptorRelativeWorkerError, case .cannotOpenPath = error else {
                XCTFail("must reject symlink component"); return
            }
        }
    }


    func testWorkerRequiresAuthenticatedRequestAuthorization() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let staging = base.appendingPathComponent("staging", isDirectory: true)
        let destination = root.appendingPathComponent("inject", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let dylib = staging.appendingPathComponent("Example.dylib")
        let plist = staging.appendingPathComponent("Example.plist")
        try Data("d".utf8).write(to: dylib); try Data("p".utf8).write(to: plist)
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .preparePair,
            environment: "rootless", deploymentRoot: root.path, dylibFilename: "Example.dylib",
            plistFilename: "Example.plist", stagedDylibPath: dylib.path, stagedPlistPath: plist.path,
            destinationDirectory: destination.path)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root,
            ownershipProvider: AlwaysUnownedProvider(), requestAuthorizer: DenyAuthorizedRequest())
        do { _ = try await worker.perform(request); XCTFail("unauthenticated request must be rejected") }
        catch { XCTAssertEqual(error as? DescriptorRelativeWorkerError, .unauthorized) }
    }

    func testWorkerRejectsDpkgOwnedDestinationEvenWhenPathIsMissing() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let staging = base.appendingPathComponent("staging", isDirectory: true)
        let destination = root.appendingPathComponent("inject", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let dylib = staging.appendingPathComponent("Example.dylib")
        let plist = staging.appendingPathComponent("Example.plist")
        try Data("d".utf8).write(to: dylib); try Data("p".utf8).write(to: plist)
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .preparePair,
            environment: "rootless", deploymentRoot: root.path, dylibFilename: "Example.dylib",
            plistFilename: "Example.plist", stagedDylibPath: dylib.path, stagedPlistPath: plist.path,
            destinationDirectory: destination.path)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root,
            ownershipProvider: PackageOwnedProvider(), requestAuthorizer: AllowAuthorizedRequest())
        do { _ = try await worker.perform(request); XCTFail("DPKG-owned path must be rejected") }
        catch { XCTAssertEqual(error as? DescriptorRelativeWorkerError, .packageOwnedDestination) }
    }

    private func copy(_ request: PluginPairWorkerRequest, operation: PluginPairWorkerOperation) -> PluginPairWorkerRequest {
        PluginPairWorkerRequest(transactionID: request.transactionID, operation: operation,
            environment: request.environment, deploymentRoot: request.deploymentRoot,
            dylibFilename: request.dylibFilename, plistFilename: request.plistFilename,
            stagedDylibPath: request.stagedDylibPath, stagedPlistPath: request.stagedPlistPath,
            destinationDirectory: request.destinationDirectory)
    }
}
