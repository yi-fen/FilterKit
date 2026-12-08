import Foundation

/// Facts collected from the running app/device. Configuration or source-code presence alone
/// must never be converted into a positive privilege capability.
public struct PrivilegeProbeEvidence: Sendable, Equatable {
    public var finalSignatureInspected: Bool
    public var signingIdentifier: String?
    public var observedEntitlements: Set<String>
    public var personaSpawnAttempted: Bool
    public var personaSpawnExitStatus: Int32?
    public var personaChildEffectiveUID: UInt32?
    public var personaChildEffectiveGID: UInt32?
    public var dopamineDomainAuthorizedForCaller: Bool
    public var dopamineRootLeaseAcquired: Bool
    public var helperPeerAuthenticated: Bool
    public var helperEffectiveUID: UInt32?
    public var helperProtocolVersionMatched: Bool
    public var deploymentWriteProbePassed: Bool
    public var rollbackProbePassed: Bool
    public var ownershipGuardProbePassed: Bool

    public init(finalSignatureInspected: Bool = false, signingIdentifier: String? = nil,
                observedEntitlements: Set<String> = [], personaSpawnAttempted: Bool = false,
                personaSpawnExitStatus: Int32? = nil, personaChildEffectiveUID: UInt32? = nil,
                personaChildEffectiveGID: UInt32? = nil, dopamineDomainAuthorizedForCaller: Bool = false,
                dopamineRootLeaseAcquired: Bool = false, helperPeerAuthenticated: Bool = false,
                helperEffectiveUID: UInt32? = nil, helperProtocolVersionMatched: Bool = false,
                deploymentWriteProbePassed: Bool = false, rollbackProbePassed: Bool = false,
                ownershipGuardProbePassed: Bool = false) {
        self.finalSignatureInspected = finalSignatureInspected
        self.signingIdentifier = signingIdentifier
        self.observedEntitlements = observedEntitlements
        self.personaSpawnAttempted = personaSpawnAttempted
        self.personaSpawnExitStatus = personaSpawnExitStatus
        self.personaChildEffectiveUID = personaChildEffectiveUID
        self.personaChildEffectiveGID = personaChildEffectiveGID
        self.dopamineDomainAuthorizedForCaller = dopamineDomainAuthorizedForCaller
        self.dopamineRootLeaseAcquired = dopamineRootLeaseAcquired
        self.helperPeerAuthenticated = helperPeerAuthenticated
        self.helperEffectiveUID = helperEffectiveUID
        self.helperProtocolVersionMatched = helperProtocolVersionMatched
        self.deploymentWriteProbePassed = deploymentWriteProbePassed
        self.rollbackProbePassed = rollbackProbePassed
        self.ownershipGuardProbePassed = ownershipGuardProbePassed
    }
}

public enum PrivilegeReadinessEvaluator {
    public static func evaluate(_ mechanism: PrivilegeMechanism,
                                evidence: PrivilegeProbeEvidence) -> PrivilegeCapability {
        let fileTransactionProbesPassed = evidence.deploymentWriteProbePassed
            && evidence.rollbackProbePassed && evidence.ownershipGuardProbePassed

        switch mechanism {
        case .persona99Spawn:
            let requiredPersonaEntitlements: Set<String> = ["com.apple.private.persona-mgmt", "com.apple.private.spawn-subsystem-root"]
            let rootChildVerified = evidence.finalSignatureInspected
                && requiredPersonaEntitlements.isSubset(of: evidence.observedEntitlements)
                && evidence.personaSpawnAttempted
                && evidence.personaSpawnExitStatus == 0
                && evidence.personaChildEffectiveUID == 0
                && evidence.personaChildEffectiveGID == 0
            return PrivilegeCapability(mechanism: mechanism,
                                       canSpawnRootProcess: rootChildVerified,
                                       canPerformFileTransaction: rootChildVerified && fileTransactionProbesPassed,
                                       evidence: rootChildVerified
                                        ? (fileTransactionProbesPassed ? "Persona 99 identity and deployment transaction probes passed." : "Persona 99 child identity verified; deployment transaction probes are incomplete.")
                                        : "Persona 99 is unverified: final signature inspection and a successful child UID/GID 0 probe are required.")
        case .dopamineRootLease:
            let leaseVerified = evidence.finalSignatureInspected
                && evidence.dopamineDomainAuthorizedForCaller
                && evidence.dopamineRootLeaseAcquired
            return PrivilegeCapability(mechanism: mechanism, canSpawnRootProcess: false,
                                       canPerformFileTransaction: leaseVerified && fileTransactionProbesPassed,
                                       evidence: leaseVerified
                                        ? (fileTransactionProbesPassed ? "Dopamine root lease and deployment transaction probes passed." : "Dopamine root lease verified; deployment transaction probes are incomplete.")
                                        : "Dopamine root lease is unavailable until caller authorization and a real lease probe are verified.")
        case .filterKitHelper:
            let helperVerified = evidence.finalSignatureInspected
                && evidence.helperPeerAuthenticated
                && evidence.helperEffectiveUID == 0
                && evidence.helperProtocolVersionMatched
            return PrivilegeCapability(mechanism: mechanism, canSpawnRootProcess: false,
                                       canPerformFileTransaction: helperVerified && fileTransactionProbesPassed,
                                       evidence: helperVerified
                                        ? (fileTransactionProbesPassed ? "Authenticated root helper and deployment transaction probes passed." : "Helper identity verified; deployment transaction probes are incomplete.")
                                        : "Helper is unverified: authenticated peer identity, UID 0, protocol match, and final client signature inspection are required.")
        case .unavailable:
            return PrivilegeCapability(mechanism: .unavailable, canSpawnRootProcess: false,
                                       canPerformFileTransaction: false,
                                       evidence: "No privileged execution mechanism has passed runtime verification.")
        }
    }
}
