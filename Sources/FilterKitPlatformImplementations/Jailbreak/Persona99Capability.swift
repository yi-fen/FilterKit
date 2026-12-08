import Foundation
import FilterKitPlatformAbstraction
#if os(iOS) && canImport(FilterKitApplePrivateBridge)
import FilterKitApplePrivateBridge
#endif

/// Executes the real Persona 99 identity probe on iOS. On non-iOS hosts it fails closed.
public struct RuntimePersona99RootSpawner: Persona99RootSpawner {
    public init() {}

    public func probeIdentity() async throws -> Persona99ProcessIdentity {
        #if os(iOS) && canImport(FilterKitApplePrivateBridge)
        var spawnError: Int32 = 0
        var exitStatus: Int32 = -1
        var outputPointer: UnsafeMutablePointer<CChar>?
        let bridgeStatus = FKRunPersona99IdentityProbe(&spawnError, &exitStatus, &outputPointer)
        defer { if let outputPointer { FKFreeBridgeCString(outputPointer) } }
        let output = outputPointer.map { String(cString: $0) } ?? ""
        guard bridgeStatus == 0 else {
            return Persona99ProcessIdentity(spawnError: spawnError == 0 ? bridgeStatus : spawnError,
                                            childExitStatus: exitStatus, effectiveUID: nil, effectiveGID: nil, rawOutput: output)
        }
        let identity = Self.parseIDOutput(output)
        return Persona99ProcessIdentity(spawnError: 0, childExitStatus: exitStatus,
                                        effectiveUID: identity.uid, effectiveGID: identity.gid, rawOutput: output)
        #else
        return Persona99ProcessIdentity(spawnError: 95, childExitStatus: -1, effectiveUID: nil, effectiveGID: nil,
                                        rawOutput: "Persona 99 probe is only available in the iOS runtime.")
        #endif
    }

    private static func parseIDOutput(_ output: String) -> (uid: UInt32?, gid: UInt32?) {
        let pattern = #"uid=(\d+).*?gid=(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
              let uidRange = Range(match.range(at: 1), in: output),
              let gidRange = Range(match.range(at: 2), in: output) else { return (nil, nil) }
        return (UInt32(output[uidRange]), UInt32(output[gidRange]))
    }
}

/// Evaluates the runtime probe without granting deployment capability. Final signature inspection
/// and transactional write/rollback/ownership probes remain independent mandatory evidence.
public struct Persona99Capability: Sendable {
    private let spawner: any Persona99RootSpawner
    public init(spawner: any Persona99RootSpawner = RuntimePersona99RootSpawner()) { self.spawner = spawner }
    public func probe() async throws -> Persona99ProcessIdentity { try await spawner.probeIdentity() }

    /// Reads the effective signed entitlements; missing private SecTask symbols fail closed.
    public func inspectFinalCodeSigning() async -> RuntimeCodeSigningEvidence {
        #if os(iOS) && canImport(FilterKitApplePrivateBridge)
        var status: Int32 = -1
        var identifierPointer: UnsafeMutablePointer<CChar>?
        var persona: Int32 = 0
        var spawnRoot: Int32 = 0
        let result = FKInspectCurrentCodeSigning(&status, &identifierPointer, &persona, &spawnRoot)
        defer { if let identifierPointer { FKFreeBridgeCString(identifierPointer) } }
        let identifier = identifierPointer.map { String(cString: $0) }
        return RuntimeCodeSigningEvidence(inspectionSucceeded: result == 0 && status == 0 && !(identifier?.isEmpty ?? true),
                                          signingIdentifier: identifier,
                                          personaManagementEntitled: persona == 1,
                                          spawnSubsystemRootEntitled: spawnRoot == 1)
        #else
        return RuntimeCodeSigningEvidence(inspectionSucceeded: false, signingIdentifier: nil,
                                          personaManagementEntitled: false, spawnSubsystemRootEntitled: false)
        #endif
    }

    /// Produces evidence for the common evaluator. This deliberately leaves final-signature
    /// inspection and deployment transaction probes false; an identity probe alone cannot
    /// authorize system-directory writes.
    public func probeEvidence() async throws -> PrivilegeProbeEvidence {
        let signature = await inspectFinalCodeSigning()
        var evidence = PrivilegeProbeEvidence(finalSignatureInspected: signature.inspectionSucceeded,
                                              signingIdentifier: signature.signingIdentifier)
        if signature.personaManagementEntitled { evidence.observedEntitlements.insert("com.apple.private.persona-mgmt") }
        if signature.spawnSubsystemRootEntitled { evidence.observedEntitlements.insert("com.apple.private.spawn-subsystem-root") }
        // Do not invoke the Persona 99 spawn path unless both required entitlements
        // were observed in the running app's final signature.
        guard signature.permitsPersona99Probe else { return evidence }
        let identity = try await probe()
        evidence.personaSpawnAttempted = true
        evidence.personaSpawnExitStatus = identity.spawnError == 0 ? identity.childExitStatus : identity.spawnError
        evidence.personaChildEffectiveUID = identity.effectiveUID
        evidence.personaChildEffectiveGID = identity.effectiveGID
        return evidence
    }
}
