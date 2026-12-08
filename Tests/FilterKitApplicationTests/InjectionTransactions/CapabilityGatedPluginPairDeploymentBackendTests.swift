import XCTest
import FilterKitCore
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

final class CapabilityGatedPluginPairDeploymentBackendTests: XCTestCase {
    func testUnavailableCapabilityBlocksBeforeBackendEntry() async throws {
        let backend = CountingDeploymentBackend()
        let gate = CapabilityGatedPluginPairDeploymentBackend(
            base: backend,
            capabilityProvider: FixedDeploymentCapabilityProvider(.init(
                mechanism: .persona99Spawn, canSpawnRootProcess: true,
                canPerformFileTransaction: false, evidence: "identity only; transaction probes incomplete")))

        do {
            _ = try await gate.makeRecord(dylib: URL(fileURLWithPath: "/tmp/Test.dylib"),
                                          filterData: Data(), targetBundleIdentifier: "com.example.app")
            XCTFail("Expected fail-closed authorization")
        } catch let error as DeploymentAuthorizationError {
            XCTAssertEqual(error, .privilegedFileTransactionUnavailable("identity only; transaction probes incomplete"))
        }
        let calls = await backend.snapshot()
        XCTAssertEqual(calls.makeRecord, 0)
    }

    func testRollbackRemainsAvailableAfterCapabilityLoss() async throws {
        let backend = CountingDeploymentBackend()
        let gate = CapabilityGatedPluginPairDeploymentBackend(
            base: backend,
            capabilityProvider: FixedDeploymentCapabilityProvider(.init(
                mechanism: .unavailable, canSpawnRootProcess: false,
                canPerformFileTransaction: false, evidence: "runtime capability unavailable")))
        try await gate.rollback(record: Self.record())
        let calls = await backend.snapshot()
        XCTAssertEqual(calls.rollback, 1)
    }

    func testFullyVerifiedCapabilityForwardsForwardOperations() async throws {
        let backend = CountingDeploymentBackend()
        let gate = CapabilityGatedPluginPairDeploymentBackend(
            base: backend,
            capabilityProvider: FixedDeploymentCapabilityProvider(.init(
                mechanism: .persona99Spawn, canSpawnRootProcess: true,
                canPerformFileTransaction: true, evidence: "all runtime transaction probes passed")))
        let record = try await gate.makeRecord(dylib: URL(fileURLWithPath: "/tmp/Test.dylib"),
                                               filterData: Data(), targetBundleIdentifier: "com.example.app")
        try await gate.prepare(record: record, filterData: Data())
        try await gate.commit(record: record)
        try await gate.verify(record: record)
        let calls = await backend.snapshot()
        XCTAssertEqual(calls.makeRecord, 1)
        XCTAssertEqual(calls.prepare, 1)
        XCTAssertEqual(calls.commit, 1)
        XCTAssertEqual(calls.verify, 1)
    }

    private static func record() -> DeploymentTransactionRecord {
        DeploymentTransactionRecord(pluginIdentifier: "com.example.tweak", targetBundleIdentifier: "com.example.app",
                                    sourceDylibPath: "/tmp/Test.dylib", destinationDylibPath: "/var/jb/usr/lib/TweakInject/Test.dylib",
                                    destinationPlistPath: "/var/jb/usr/lib/TweakInject/Test.plist")
    }
}

private struct FixedDeploymentCapabilityProvider: DeploymentCapabilityProviding {
    let value: PrivilegeCapability
    init(_ value: PrivilegeCapability) { self.value = value }
    func deploymentCapability() async -> PrivilegeCapability { value }
}

private actor CountingDeploymentBackend: PluginPairDeploymentBackend {
    private var makeRecordCount = 0
    private var prepareCount = 0
    private var commitCount = 0
    private var verifyCount = 0
    private var rollbackCount = 0

    func makeRecord(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> DeploymentTransactionRecord {
        makeRecordCount += 1
        return DeploymentTransactionRecord(pluginIdentifier: "com.example.tweak", targetBundleIdentifier: targetBundleIdentifier,
                                           sourceDylibPath: dylib.path, destinationDylibPath: "/var/jb/usr/lib/TweakInject/Test.dylib",
                                           destinationPlistPath: "/var/jb/usr/lib/TweakInject/Test.plist")
    }
    func prepare(record: DeploymentTransactionRecord, filterData: Data) async throws { prepareCount += 1 }
    func commit(record: DeploymentTransactionRecord) async throws { commitCount += 1 }
    func verify(record: DeploymentTransactionRecord) async throws { verifyCount += 1 }
    func rollback(record: DeploymentTransactionRecord) async throws { rollbackCount += 1 }

    func snapshot() -> (makeRecord: Int, prepare: Int, commit: Int, verify: Int, rollback: Int) {
        (makeRecordCount, prepareCount, commitCount, verifyCount, rollbackCount)
    }
}
