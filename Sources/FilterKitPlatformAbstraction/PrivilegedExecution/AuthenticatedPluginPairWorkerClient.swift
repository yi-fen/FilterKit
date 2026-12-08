import Foundation

/// CodeDirectory identifiers are pinned in code as well as in the build script; the worker
/// never trusts a caller-provided or mutable Info.plist value as the expected identity.
public enum FilterKitCodeSigningIdentifiers {
    public static let application = "com.filterkit.app"
    public static let privilegedWorker = "com.filterkit.app.worker"
}

/// Identity returned by the authenticated worker transport. `transportPeerVerified` must be
/// derived from the OS transport's peer credentials/audit token, never supplied by the UI.
public struct PluginPairWorkerIdentity: Sendable, Equatable {
    public let protocolVersion: Int
    public let signingIdentifier: String
    public let signingTeamIdentifier: String?
    public let effectiveUID: UInt32
    public let transportPeerVerified: Bool

    public init(protocolVersion: Int, signingIdentifier: String, signingTeamIdentifier: String?,
                effectiveUID: UInt32, transportPeerVerified: Bool) {
        self.protocolVersion = protocolVersion
        self.signingIdentifier = signingIdentifier
        self.signingTeamIdentifier = signingTeamIdentifier
        self.effectiveUID = effectiveUID
        self.transportPeerVerified = transportPeerVerified
    }
}

/// Marker contract for a real IPC client. A direct in-process worker does not conform by default.
/// Implementations must bind handshake identity and every request to the same authenticated peer.
public protocol AuthenticatedPluginPairWorkerClient: ConstrainedPluginPairWorker {
    func handshake() async throws -> PluginPairWorkerIdentity
}

public enum AuthenticatedWorkerError: Error, Sendable, Equatable {
    case untrustedPeer
    case protocolMismatch
    case wrongSigningIdentity
    case insufficientPrivilege
}

/// Evidence collected by the worker process itself. Self-reported signing information is useful
/// for diagnostics, but it is not a substitute for an OS-authenticated peer credential.
public struct PluginPairWorkerSignatureEvidence: Sendable, Equatable {
    public let signingIdentifier: String?
    public let signingTeamIdentifier: String?
    public let signatureInspected: Bool
    public let effectiveUID: UInt32
    public let effectiveGID: UInt32
    public let parentIdentityVerified: Bool

    public init(signingIdentifier: String?, signingTeamIdentifier: String? = nil,
                signatureInspected: Bool, effectiveUID: UInt32, effectiveGID: UInt32,
                parentIdentityVerified: Bool) {
        self.signingIdentifier = signingIdentifier
        self.signingTeamIdentifier = signingTeamIdentifier
        self.signatureInspected = signatureInspected
        self.effectiveUID = effectiveUID
        self.effectiveGID = effectiveGID
        self.parentIdentityVerified = parentIdentityVerified
    }
}

/// Converts worker evidence into an authenticated identity only when every independent check
/// succeeds. A kernel peer PID/credential snapshot is only partial evidence and cannot replace
/// parent Signing Identifier, Team Identifier, and entitlement verification.
public enum PluginPairWorkerIdentityPolicy {
    public static func evaluate(_ evidence: PluginPairWorkerSignatureEvidence,
                                expectedSigningIdentifier: String,
                                expectedTeamIdentifier: String?,
                                protocolVersion: Int = PluginPairWorkerWireProtocol.currentVersion) throws -> PluginPairWorkerIdentity {
        guard evidence.signatureInspected,
              let identifier = evidence.signingIdentifier, !identifier.isEmpty,
              identifier == expectedSigningIdentifier else {
            throw AuthenticatedWorkerError.wrongSigningIdentity
        }
        if let expectedTeamIdentifier, evidence.signingTeamIdentifier != expectedTeamIdentifier {
            throw AuthenticatedWorkerError.wrongSigningIdentity
        }
        guard evidence.effectiveUID == 0, evidence.effectiveGID == 0 else {
            throw AuthenticatedWorkerError.insufficientPrivilege
        }
        guard evidence.parentIdentityVerified else {
            throw AuthenticatedWorkerError.untrustedPeer
        }
        return PluginPairWorkerIdentity(protocolVersion: protocolVersion,
                                        signingIdentifier: identifier,
                                        signingTeamIdentifier: evidence.signingTeamIdentifier,
                                        effectiveUID: evidence.effectiveUID,
                                        transportPeerVerified: true)
    }
}


/// Partial kernel-authenticated peer evidence from a connected Darwin AF_UNIX socket.
/// This deliberately does not claim a complete code-signing identity.
public struct PluginPairWorkerKernelPeerEvidence: Sendable, Equatable {
    public let peerPID: Int32
    public let expectedParentPID: Int32
    public let peerUID: UInt32
    public let peerGID: UInt32
    public let executablePath: String?
    public let expectedExecutablePath: String
    public let codeSignatureValid: Bool

    public init(peerPID: Int32, expectedParentPID: Int32, peerUID: UInt32, peerGID: UInt32,
                executablePath: String?, expectedExecutablePath: String, codeSignatureValid: Bool) {
        self.peerPID = peerPID
        self.expectedParentPID = expectedParentPID
        self.peerUID = peerUID
        self.peerGID = peerGID
        self.executablePath = executablePath
        self.expectedExecutablePath = expectedExecutablePath
        self.codeSignatureValid = codeSignatureValid
    }
}

public enum PluginPairWorkerKernelPeerPolicy {
    /// Confirms only that the socket's kernel-reported peer is the expected live parent process,
    /// runs under a non-root app UID, has a valid code signature, and resolves to the expected
    /// executable path. Full parent identity remains false until identifier/team/entitlements
    /// are independently inspected from an OS-authenticated process credential.
    public static func evaluate(_ evidence: PluginPairWorkerKernelPeerEvidence) -> Bool {
        guard evidence.peerPID > 1,
              evidence.peerPID == evidence.expectedParentPID,
              evidence.peerUID > 0,
              evidence.peerGID > 0,
              evidence.codeSignatureValid,
              let actual = evidence.executablePath, !actual.isEmpty,
              !evidence.expectedExecutablePath.isEmpty else { return false }
        return URL(fileURLWithPath: actual).standardizedFileURL.path ==
            URL(fileURLWithPath: evidence.expectedExecutablePath).standardizedFileURL.path
    }
}

/// Complete process-identity evidence assembled from the socket peer PID, kernel csops data,
/// the live process CDHash, and the matching CodeDirectory in the executable image. Team IDs
/// may be absent only for an explicitly observed ad-hoc signature on both sides.
public struct PluginPairWorkerProcessCodeIdentityEvidence: Sendable, Equatable {
    public let peerPID: Int32
    public let expectedParentPID: Int32
    public let peerUID: UInt32
    public let peerGID: UInt32
    public let executablePath: String?
    public let expectedExecutablePath: String
    public let codeSignatureValid: Bool
    public let signingIdentifier: String?
    public let expectedSigningIdentifier: String
    public let teamIdentifier: String?
    public let workerTeamIdentifier: String?
    public let adHocSigned: Bool
    public let workerAdHocSigned: Bool
    public let requiredEntitlementsVerified: Bool
    public let codeDirectoryHash: String?
    public let processStartTime: UInt64

    public init(peerPID: Int32, expectedParentPID: Int32, peerUID: UInt32, peerGID: UInt32,
                executablePath: String?, expectedExecutablePath: String, codeSignatureValid: Bool,
                signingIdentifier: String?, expectedSigningIdentifier: String,
                teamIdentifier: String?, workerTeamIdentifier: String?, adHocSigned: Bool,
                workerAdHocSigned: Bool, requiredEntitlementsVerified: Bool,
                codeDirectoryHash: String?, processStartTime: UInt64) {
        self.peerPID = peerPID
        self.expectedParentPID = expectedParentPID
        self.peerUID = peerUID
        self.peerGID = peerGID
        self.executablePath = executablePath
        self.expectedExecutablePath = expectedExecutablePath
        self.codeSignatureValid = codeSignatureValid
        self.signingIdentifier = signingIdentifier
        self.expectedSigningIdentifier = expectedSigningIdentifier
        self.teamIdentifier = teamIdentifier
        self.workerTeamIdentifier = workerTeamIdentifier
        self.adHocSigned = adHocSigned
        self.workerAdHocSigned = workerAdHocSigned
        self.requiredEntitlementsVerified = requiredEntitlementsVerified
        self.codeDirectoryHash = codeDirectoryHash
        self.processStartTime = processStartTime
    }
}

public enum PluginPairWorkerProcessCodeIdentityPolicy {
    public static func evaluate(_ evidence: PluginPairWorkerProcessCodeIdentityEvidence) -> Bool {
        guard evidence.peerPID > 1,
              evidence.peerPID == evidence.expectedParentPID,
              evidence.peerUID > 0, evidence.peerGID > 0,
              evidence.codeSignatureValid,
              let path = evidence.executablePath, !path.isEmpty,
              !evidence.expectedExecutablePath.isEmpty,
              URL(fileURLWithPath: path).standardizedFileURL.path ==
                URL(fileURLWithPath: evidence.expectedExecutablePath).standardizedFileURL.path,
              let identifier = evidence.signingIdentifier, !identifier.isEmpty,
              identifier == evidence.expectedSigningIdentifier,
              evidence.requiredEntitlementsVerified,
              let hash = evidence.codeDirectoryHash, hash.count == 40,
              hash.allSatisfy({ $0.isHexDigit }),
              evidence.processStartTime > 0 else { return false }

        switch (evidence.teamIdentifier, evidence.workerTeamIdentifier) {
        case let (parent?, worker?):
            return !parent.isEmpty && parent == worker
        case (nil, nil):
            // ldid/ad-hoc package builds have no Team ID. Accept this only when the kernel
            // reports both binaries as ad-hoc signed; never treat a missing Team ID as a match
            // for a certificate-signed binary.
            return evidence.adHocSigned && evidence.workerAdHocSigned
        default:
            return false
        }
    }
}
