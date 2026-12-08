import Foundation

/// Identity observed inside a child launched with the Persona 99 override.
/// A successful spawn is not itself proof of a root-capable process.
public struct Persona99ProcessIdentity: Sendable, Equatable {
    public let spawnError: Int32
    public let childExitStatus: Int32
    public let effectiveUID: UInt32?
    public let effectiveGID: UInt32?
    public let rawOutput: String

    public init(spawnError: Int32, childExitStatus: Int32, effectiveUID: UInt32?, effectiveGID: UInt32?, rawOutput: String) {
        self.spawnError = spawnError
        self.childExitStatus = childExitStatus
        self.effectiveUID = effectiveUID
        self.effectiveGID = effectiveGID
        self.rawOutput = rawOutput
    }

    public var verifiedRootIdentity: Bool {
        spawnError == 0 && childExitStatus == 0 && effectiveUID == 0 && effectiveGID == 0
    }
}

/// Narrow bridge: only performs the bundled, read-only identity probe. It does not expose
/// arbitrary root command execution or file deployment.
public protocol Persona99RootSpawner: Sendable {
    func probeIdentity() async throws -> Persona99ProcessIdentity
}

/// Dopamine Root Lease is intentionally modeled separately; current Dopamine source restricts
/// its XPC domain to the Dopamine application.
public protocol DopamineRootLeaseBridge: Sendable {
    func acquireRootLease() async throws
    func releaseRootLease() async throws
}

/// Values read from the process' effective, final code signature at runtime.
/// An unavailable inspection API is represented as `inspectionSucceeded == false`.
public struct RuntimeCodeSigningEvidence: Sendable, Equatable {
    public let inspectionSucceeded: Bool
    public let signingIdentifier: String?
    public let personaManagementEntitled: Bool
    public let spawnSubsystemRootEntitled: Bool

    public init(inspectionSucceeded: Bool, signingIdentifier: String?,
                personaManagementEntitled: Bool, spawnSubsystemRootEntitled: Bool) {
        self.inspectionSucceeded = inspectionSucceeded
        self.signingIdentifier = signingIdentifier
        self.personaManagementEntitled = personaManagementEntitled
        self.spawnSubsystemRootEntitled = spawnSubsystemRootEntitled
    }

    public var permitsPersona99Probe: Bool {
        inspectionSucceeded && personaManagementEntitled && spawnSubsystemRootEntitled
    }
}
