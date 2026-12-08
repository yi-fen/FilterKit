import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

private struct IdentityResponseLauncher: Persona99WorkerProcessLaunching {
    var parentVerified: Bool = true
    func launch(workerURL: URL, requestFrame: Data) async throws -> Persona99WorkerLaunchResult {
        let request = try PluginPairWorkerWireProtocol.decode(
            PluginPairWorkerWireProtocol.RequestEnvelope.self, from: requestFrame
        )
        let isHandshake = request.request.operation == .handshake
        let response = PluginPairWorkerWireProtocol.ResponseEnvelope(
            requestID: request.requestID,
            succeeded: isHandshake && parentVerified,
            errorCode: parentVerified ? (isHandshake ? nil : "worker_operation_backend_not_connected") : "parent_identity_policy_mismatch",
            effectiveUID: 0, effectiveGID: 0,
            workerSigningIdentifier: "com.filterkit.worker", workerSignatureInspected: true,
            parentIdentityVerified: parentVerified, parentPeerCredentialVerified: true,
            parentPeerPID: Int32(getpid()), parentPeerUID: UInt32(getuid()), parentPeerGID: UInt32(getgid()),
            parentPeerCodeSignatureValid: true,
            parentSigningIdentifier: "com.filterkit.app", parentTeamIdentifier: "TEAM123",
            parentRequiredEntitlementsVerified: true, parentAdHocSigned: false,
            parentCodeDirectoryHash: String(repeating: "a", count: 40), parentProcessStartTime: 1234,
            workerTeamIdentifier: "TEAM123", workerAdHocSigned: false, teamIdentityMatched: true
        )
        return Persona99WorkerLaunchResult(
            spawnError: 0,
            childExitStatus: isHandshake && parentVerified ? 0 : 78,
            responseFrame: try PluginPairWorkerWireProtocol.encode(response)
        )
    }
}

final class RuntimeAuthenticatedPluginPairWorkerClientTests: XCTestCase {
    private func client(parentVerified: Bool = true) throws -> RuntimeAuthenticatedPluginPairWorkerClient {
        try RuntimeAuthenticatedPluginPairWorkerClient(
            launcher: IdentityResponseLauncher(parentVerified: parentVerified),
            workerURL: URL(fileURLWithPath: "/tmp/FilterKitPrivilegedWorker"),
            expectedWorkerSigningIdentifier: "com.filterkit.worker",
            expectedTeamIdentifier: "TEAM123",
            parentSigningIdentifier: "com.filterkit.app",
            environment: "rootless"
        )
    }

    func testHandshakeAcceptsKernelBoundBidirectionalIdentity() async throws {
        let identity = try await client().handshake()
        XCTAssertEqual(identity.protocolVersion, PluginPairWorkerWireProtocol.currentVersion)
        XCTAssertEqual(identity.signingIdentifier, "com.filterkit.worker")
        XCTAssertEqual(identity.signingTeamIdentifier, "TEAM123")
        XCTAssertEqual(identity.effectiveUID, 0)
        XCTAssertTrue(identity.transportPeerVerified)
    }

    func testHandshakeRejectsUnverifiedParentIdentity() async throws {
        do {
            _ = try await client(parentVerified: false).handshake()
            XCTFail("A worker must not be trusted when it cannot authenticate the parent process.")
        } catch let error as RuntimePluginPairWorkerClientError {
            XCTAssertEqual(error, .unauthenticatedParent)
        }
    }

    func testAuthenticatedButNotYetConnectedOperationBackendFailsClosed() async throws {
        let request = PluginPairWorkerRequest(
            transactionID: UUID(), operation: .preparePair, environment: "rootless",
            deploymentRoot: "/var/jb", dylibFilename: "Example.dylib", plistFilename: "Example.plist",
            stagedDylibPath: "/var/mobile/stage/Example.dylib", stagedPlistPath: "/var/mobile/stage/Example.plist",
            destinationDirectory: "/var/jb/usr/lib/TweakInject"
        )
        do {
            _ = try await client().perform(request)
            XCTFail("Identity authentication must not be mistaken for an implemented deployment operation.")
        } catch let error as RuntimePluginPairWorkerClientError {
            XCTAssertEqual(error, .operationRejected("worker_operation_backend_not_connected"))
        }
    }
}
