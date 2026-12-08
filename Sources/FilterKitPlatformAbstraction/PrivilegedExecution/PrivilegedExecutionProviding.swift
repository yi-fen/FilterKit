import Foundation

public enum PrivilegeMechanism: String, Sendable, Equatable { case dopamineRootLease, persona99Spawn, filterKitHelper, unavailable }
public struct PrivilegeCapability: Sendable, Equatable {
    public let mechanism: PrivilegeMechanism
    public let canSpawnRootProcess: Bool
    public let canPerformFileTransaction: Bool
    public let evidence: String
    public init(mechanism: PrivilegeMechanism, canSpawnRootProcess: Bool, canPerformFileTransaction: Bool, evidence: String) {
        self.mechanism = mechanism; self.canSpawnRootProcess = canSpawnRootProcess
        self.canPerformFileTransaction = canPerformFileTransaction; self.evidence = evidence
    }
}

/// Root acquisition and deployment are separate capabilities. A root-capable spawn alone is not a safe installer.
public protocol PrivilegedExecutionProviding: Sendable {
    func capability() async -> PrivilegeCapability
    func perform<T: Sendable>(_ operation: @Sendable () throws -> T) async throws -> T
}

/// Narrow, authenticated helper contract. Implemented by a launchd-registered FilterKit helper installed by a trusted package.
public protocol FilterKitHelperClient: Sendable {
    func handshake() async throws -> HelperIdentity
    func deploy(request: HelperDeploymentRequest) async throws -> HelperDeploymentReceipt
}
public struct HelperIdentity: Sendable, Equatable {
    public let protocolVersion: Int
    public let signingIdentifier: String
    public let signingTeamIdentifier: String?
    public let effectiveUID: UInt32
    public let transportPeerVerified: Bool
    public init(protocolVersion: Int, signingIdentifier: String, signingTeamIdentifier: String?, effectiveUID: UInt32, transportPeerVerified: Bool) {
        self.protocolVersion = protocolVersion; self.signingIdentifier = signingIdentifier
        self.signingTeamIdentifier = signingTeamIdentifier; self.effectiveUID = effectiveUID; self.transportPeerVerified = transportPeerVerified
    }
}
public struct HelperDeploymentRequest: Sendable, Equatable {
    public let transactionID: UUID
    /// Local descriptor for the dylib. The IPC transport MUST transfer the underlying open
    /// file handle to the helper; sending the numeric descriptor value is not sufficient.
    public let dylibFileDescriptor: Int32
    public let dylibByteCount: UInt64
    public let dylibFilename: String
    /// Filter plist is small metadata and may be sent inline.
    public let filterData: Data
    public let targetBundleIdentifier: String
    public init(transactionID: UUID = UUID(), dylibFileDescriptor: Int32, dylibByteCount: UInt64,
                dylibFilename: String, filterData: Data, targetBundleIdentifier: String) {
        self.transactionID = transactionID; self.dylibFileDescriptor = dylibFileDescriptor
        self.dylibByteCount = dylibByteCount; self.dylibFilename = dylibFilename
        self.filterData = filterData; self.targetBundleIdentifier = targetBundleIdentifier
    }
}
public struct HelperDeploymentReceipt: Sendable, Equatable {
    public let transactionID: UUID
    public let deployedPaths: [String]
    public let manifestIdentifier: String
    public let verified: Bool
    public init(transactionID: UUID, deployedPaths: [String], manifestIdentifier: String, verified: Bool) {
        self.transactionID = transactionID; self.deployedPaths = deployedPaths
        self.manifestIdentifier = manifestIdentifier; self.verified = verified
    }
}
