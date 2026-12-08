import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum RuntimePluginPairWorkerClientError: Error, Sendable, Equatable {
    case launchFailed
    case malformedResponse
    case requestCorrelationFailed
    case unauthenticatedWorker
    case unauthenticatedParent
    case operationRejected(String)
}

/// Concrete on-demand Persona 99 client used by the existing JournaledPluginDeployment backend.
/// Each operation gets a fresh one-shot worker process; no daemon or persistent privileged service
/// is created. The worker must independently authenticate this app process from kernel csops data.
public struct RuntimeAuthenticatedPluginPairWorkerClient: AuthenticatedPluginPairWorkerClient {
    private let launcher: any Persona99WorkerProcessLaunching
    private let workerURL: URL
    private let expectedWorkerSigningIdentifier: String
    private let expectedTeamIdentifier: String?
    private let parentSigningIdentifier: String
    private let protocolVersion: Int
    private let environment: String

    public init(launcher: any Persona99WorkerProcessLaunching = RuntimePersona99WorkerProcessLauncher(),
                workerURL: URL = RuntimePersona99WorkerProcessLauncher.bundledWorkerURL(),
                expectedWorkerSigningIdentifier: String = FilterKitCodeSigningIdentifiers.privilegedWorker,
                expectedTeamIdentifier: String? = nil,
                parentSigningIdentifier: String = FilterKitCodeSigningIdentifiers.application,
                environment: String,
                protocolVersion: Int = PluginPairWorkerWireProtocol.currentVersion) throws {
        guard !expectedWorkerSigningIdentifier.isEmpty, !parentSigningIdentifier.isEmpty,
              expectedTeamIdentifier == nil || !(expectedTeamIdentifier?.isEmpty ?? true),
              environment == "rootless" || environment == "roothide" else {
            throw RuntimePluginPairWorkerClientError.unauthenticatedWorker
        }
        self.launcher = launcher
        self.workerURL = workerURL
        self.expectedWorkerSigningIdentifier = expectedWorkerSigningIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.parentSigningIdentifier = parentSigningIdentifier
        self.protocolVersion = protocolVersion
        self.environment = environment
    }

    public func handshake() async throws -> PluginPairWorkerIdentity {
        let request = makeRequest(operation: .handshake)
        let response = try await exchange(request)
        return try validateAuthenticatedResponse(response, expectedRequestID: request.requestID)
    }

    public func perform(_ request: PluginPairWorkerRequest) async throws -> String {
        guard request.operation != .handshake,
              request.environment == environment else {
            throw RuntimePluginPairWorkerClientError.operationRejected("invalid_operation_context")
        }
        let envelope = PluginPairWorkerWireProtocol.RequestEnvelope(protocolVersion: protocolVersion,
                                                                     request: request)
        let response = try await exchange(envelope)
        _ = try validateAuthenticatedResponse(response, expectedRequestID: envelope.requestID)
        guard response.succeeded, let result = response.result, !result.isEmpty else {
            throw RuntimePluginPairWorkerClientError.operationRejected(response.errorCode ?? "worker_operation_rejected")
        }
        return result
    }

    private func makeRequest(operation: PluginPairWorkerOperation) -> PluginPairWorkerWireProtocol.RequestEnvelope {
        let id = UUID()
        let stem = id.uuidString.lowercased()
        let request = PluginPairWorkerRequest(transactionID: id, operation: operation,
                                              environment: environment,
                                              deploymentRoot: "/",
                                              dylibFilename: "handshake.dylib",
                                              plistFilename: "handshake.plist",
                                              stagedDylibPath: "/private/var/tmp/\(stem).dylib",
                                              stagedPlistPath: "/private/var/tmp/\(stem).plist",
                                              destinationDirectory: "/")
        return PluginPairWorkerWireProtocol.RequestEnvelope(protocolVersion: protocolVersion,
                                                            requestID: id, request: request)
    }

    private func exchange(_ envelope: PluginPairWorkerWireProtocol.RequestEnvelope) async throws
        -> PluginPairWorkerWireProtocol.ResponseEnvelope {
        let frame: Data
        do { frame = try PluginPairWorkerWireProtocol.encode(envelope) }
        catch { throw RuntimePluginPairWorkerClientError.malformedResponse }
        let launched: Persona99WorkerLaunchResult
        do { launched = try await launcher.launch(workerURL: workerURL, requestFrame: frame) }
        catch { throw RuntimePluginPairWorkerClientError.launchFailed }
        guard launched.spawnError == 0, launched.childExitStatus >= 0,
              let responseFrame = launched.responseFrame,
              let response = try? PluginPairWorkerWireProtocol.decode(
                PluginPairWorkerWireProtocol.ResponseEnvelope.self, from: responseFrame
              ) else {
            throw RuntimePluginPairWorkerClientError.malformedResponse
        }
        guard response.protocolVersion == protocolVersion, response.requestID == envelope.requestID else {
            throw RuntimePluginPairWorkerClientError.requestCorrelationFailed
        }
        guard response.succeeded ? launched.childExitStatus == 0 : launched.childExitStatus != 0 else {
            throw RuntimePluginPairWorkerClientError.malformedResponse
        }
        return response
    }

    private func validateAuthenticatedResponse(_ response: PluginPairWorkerWireProtocol.ResponseEnvelope,
                                               expectedRequestID: UUID) throws -> PluginPairWorkerIdentity {
        guard response.requestID == expectedRequestID,
              response.workerSignatureInspected,
              response.workerSigningIdentifier == expectedWorkerSigningIdentifier,
              (expectedTeamIdentifier == nil || response.workerTeamIdentifier == expectedTeamIdentifier),
              response.effectiveUID == 0, response.effectiveGID == 0 else {
            throw RuntimePluginPairWorkerClientError.unauthenticatedWorker
        }
        let teamModeVerified: Bool = {
            switch (response.parentTeamIdentifier, response.workerTeamIdentifier) {
            case let (parent?, worker?): return !parent.isEmpty && parent == worker
            case (nil, nil): return response.parentAdHocSigned && response.workerAdHocSigned
            default: return false
            }
        }()
        guard response.parentIdentityVerified,
              response.parentPeerCredentialVerified,
              response.parentPeerCodeSignatureValid,
              response.parentSigningIdentifier == parentSigningIdentifier,
              response.parentRequiredEntitlementsVerified,
              response.teamIdentityMatched, teamModeVerified,
              response.parentPeerPID == Int32(getpid()),
              response.parentPeerUID == UInt32(getuid()),
              response.parentPeerGID == UInt32(getgid()),
              let processStartTime = response.parentProcessStartTime, processStartTime > 0,
              let cdhash = response.parentCodeDirectoryHash,
              cdhash.count == 40, cdhash.allSatisfy({ $0.isHexDigit }) else {
            throw RuntimePluginPairWorkerClientError.unauthenticatedParent
        }
        let evidence = PluginPairWorkerSignatureEvidence(
            signingIdentifier: response.workerSigningIdentifier,
            signingTeamIdentifier: response.workerTeamIdentifier,
            signatureInspected: response.workerSignatureInspected,
            effectiveUID: response.effectiveUID,
            effectiveGID: response.effectiveGID,
            parentIdentityVerified: response.parentIdentityVerified && response.teamIdentityMatched
        )
        do {
            let identity = try PluginPairWorkerIdentityPolicy.evaluate(
                evidence,
                expectedSigningIdentifier: expectedWorkerSigningIdentifier,
                expectedTeamIdentifier: expectedTeamIdentifier,
                protocolVersion: protocolVersion
            )
            guard response.succeeded || response.errorCode == "worker_operation_backend_not_connected" else {
                throw RuntimePluginPairWorkerClientError.unauthenticatedWorker
            }
            return identity
        } catch {
            throw RuntimePluginPairWorkerClientError.unauthenticatedWorker
        }
    }
}
