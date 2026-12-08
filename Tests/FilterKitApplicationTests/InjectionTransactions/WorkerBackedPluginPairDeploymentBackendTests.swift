import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

private struct BackendUnownedProvider: DpkgFileOwnershipProviding {
    func ownership(of absolutePath: String) async -> DeploymentFileOwnership { .unowned }
}
private struct BackendAllowAuthorizer: PluginPairWorkerRequestAuthorizing {
    func authorize(_ request: PluginPairWorkerRequest) async -> Bool { true }
}

private actor AuthenticatedWorkerTestClient: AuthenticatedPluginPairWorkerClient {
    private let worker: DescriptorRelativePluginPairWorker
    private let identity: PluginPairWorkerIdentity

    init(worker: DescriptorRelativePluginPairWorker,
         identity: PluginPairWorkerIdentity = PluginPairWorkerIdentity(
            protocolVersion: PluginPairWorkerWireProtocol.currentVersion, signingIdentifier: "com.example.FilterKitWorker",
            signingTeamIdentifier: "TESTTEAM", effectiveUID: 0, transportPeerVerified: true)) {
        self.worker = worker
        self.identity = identity
    }

    func handshake() async throws -> PluginPairWorkerIdentity { identity }
    func perform(_ request: PluginPairWorkerRequest) async throws -> String { try await worker.perform(request) }
}

final class WorkerBackedPluginPairDeploymentBackendTests: XCTestCase {
    func testJournaledDeploymentExecutesWorkerPairAndFinalizesStaging() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let deploymentRoot = base.appendingPathComponent("jbroot", isDirectory: true)
        let destination = deploymentRoot.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        let staging = base.appendingPathComponent("app-private-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let source = base.appendingPathComponent("Example.dylib")
        try Data("test-dylib-payload".utf8).write(to: source)
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: deploymentRoot,
            ownershipProvider: BackendUnownedProvider(), requestAuthorizer: BackendAllowAuthorizer())
        let client = AuthenticatedWorkerTestClient(worker: worker)
        let backend = try WorkerBackedPluginPairDeploymentBackend(worker: client,
            stagingDirectory: staging, deploymentRoot: deploymentRoot, destinationDirectory: destination,
            environment: "rootless", expectedSigningIdentifier: "com.example.FilterKitWorker",
            expectedTeamIdentifier: "TESTTEAM")
        let journalURL = base.appendingPathComponent("journal.json")
        let deployment = JournaledPluginDeployment(backend: backend,
            journal: FileDeploymentTransactionJournal(fileURL: journalURL))

        let result = try await deployment.deploy(dylib: source,
            filterData: Data("<?xml version=\"1.0\"?><plist><dict/></plist>".utf8),
            targetBundleIdentifier: "com.example.target")

        XCTAssertTrue(result.contains("committed"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Example.dylib").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent("Example.plist").path))
        let unfinished = try await FileDeploymentTransactionJournal(fileURL: journalURL).unfinishedRecords()
        XCTAssertEqual(unfinished.count, 0)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: staging.path)
        XCTAssertTrue(remaining.isEmpty, "Terminal commit should clean staged files after Journal durability.")
    }

    func testBackendRejectsWorkerWithoutVerifiedTransportPeer() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let destination = root.appendingPathComponent("Inject", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let worker = DescriptorRelativePluginPairWorker(deploymentRoot: root,
            ownershipProvider: BackendUnownedProvider(), requestAuthorizer: BackendAllowAuthorizer())
        let identity = PluginPairWorkerIdentity(protocolVersion: PluginPairWorkerWireProtocol.currentVersion,
            signingIdentifier: "com.example.FilterKitWorker", signingTeamIdentifier: "TESTTEAM",
            effectiveUID: 0, transportPeerVerified: false)
        let client = AuthenticatedWorkerTestClient(worker: worker, identity: identity)
        let backend = try WorkerBackedPluginPairDeploymentBackend(worker: client,
            stagingDirectory: base.appendingPathComponent("stage"), deploymentRoot: root,
            destinationDirectory: destination, environment: "rootless",
            expectedSigningIdentifier: "com.example.FilterKitWorker", expectedTeamIdentifier: "TESTTEAM")
        let source = base.appendingPathComponent("Bad.dylib")
        try Data("x".utf8).write(to: source)
        let record = try await backend.makeRecord(dylib: source, filterData: Data(),
                                                  targetBundleIdentifier: "com.example.target")
        do {
            try await backend.prepare(record: record, filterData: Data("plist".utf8))
            XCTFail("Unverified transport peer must be rejected before staging or worker execution.")
        } catch let error as WorkerBackedDeploymentError {
            XCTAssertEqual(error, .workerIdentity(.untrustedPeer))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("stage").path))
    }
}
