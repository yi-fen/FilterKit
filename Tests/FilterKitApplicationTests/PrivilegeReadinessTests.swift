import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

final class PrivilegeReadinessTests: XCTestCase {
    func testDefaultEvidenceNeverGrantsPrivilege() {
        for mechanism in [PrivilegeMechanism.persona99Spawn, .dopamineRootLease, .filterKitHelper, .unavailable] {
            let result = PrivilegeReadinessEvaluator.evaluate(mechanism, evidence: PrivilegeProbeEvidence())
            XCTAssertFalse(result.canSpawnRootProcess)
            XCTAssertFalse(result.canPerformFileTransaction)
        }
    }

    func testPersona99RequiresObservedFinalSignatureAndRootChildCredentials() {
        var evidence = PrivilegeProbeEvidence(finalSignatureInspected: true,
                                              observedEntitlements: ["com.apple.private.persona-mgmt", "com.apple.private.spawn-subsystem-root"],
                                              personaSpawnAttempted: true,
                                              personaSpawnExitStatus: 0,
                                              personaChildEffectiveUID: 0,
                                              personaChildEffectiveGID: 0)
        var result = PrivilegeReadinessEvaluator.evaluate(.persona99Spawn, evidence: evidence)
        XCTAssertTrue(result.canSpawnRootProcess)
        XCTAssertFalse(result.canPerformFileTransaction)

        evidence.deploymentWriteProbePassed = true
        evidence.rollbackProbePassed = true
        evidence.ownershipGuardProbePassed = true
        result = PrivilegeReadinessEvaluator.evaluate(.persona99Spawn, evidence: evidence)
        XCTAssertTrue(result.canPerformFileTransaction)
    }

    func testPersona99RequiresBothFinalSignedPrivateEntitlements() {
        let evidence = PrivilegeProbeEvidence(finalSignatureInspected: true,
                                              observedEntitlements: ["com.apple.private.persona-mgmt"],
                                              personaSpawnAttempted: true,
                                              personaSpawnExitStatus: 0,
                                              personaChildEffectiveUID: 0,
                                              personaChildEffectiveGID: 0,
                                              deploymentWriteProbePassed: true,
                                              rollbackProbePassed: true,
                                              ownershipGuardProbePassed: true)
        let result = PrivilegeReadinessEvaluator.evaluate(.persona99Spawn, evidence: evidence)
        XCTAssertFalse(result.canSpawnRootProcess)
        XCTAssertFalse(result.canPerformFileTransaction)
    }

    func testPersona99NonRootChildIsNotAccepted() {
        let evidence = PrivilegeProbeEvidence(finalSignatureInspected: true,
                                              observedEntitlements: ["com.apple.private.persona-mgmt", "com.apple.private.spawn-subsystem-root"],
                                              personaSpawnAttempted: true,
                                              personaSpawnExitStatus: 0,
                                              personaChildEffectiveUID: 501,
                                              personaChildEffectiveGID: 501,
                                              deploymentWriteProbePassed: true,
                                              rollbackProbePassed: true,
                                              ownershipGuardProbePassed: true)
        let result = PrivilegeReadinessEvaluator.evaluate(.persona99Spawn, evidence: evidence)
        XCTAssertFalse(result.canSpawnRootProcess)
        XCTAssertFalse(result.canPerformFileTransaction)
    }

    func testDopamineLeaseRequiresCallerAuthorization() {
        var evidence = PrivilegeProbeEvidence(finalSignatureInspected: true,
                                              dopamineRootLeaseAcquired: true,
                                              deploymentWriteProbePassed: true,
                                              rollbackProbePassed: true,
                                              ownershipGuardProbePassed: true)
        XCTAssertFalse(PrivilegeReadinessEvaluator.evaluate(.dopamineRootLease, evidence: evidence).canPerformFileTransaction)
        evidence.dopamineDomainAuthorizedForCaller = true
        XCTAssertTrue(PrivilegeReadinessEvaluator.evaluate(.dopamineRootLease, evidence: evidence).canPerformFileTransaction)
    }

    func testHelperRequiresAuthenticatedPeerAndRootIdentity() {
        var evidence = PrivilegeProbeEvidence(finalSignatureInspected: true,
                                              helperPeerAuthenticated: false,
                                              helperEffectiveUID: 0,
                                              helperProtocolVersionMatched: true,
                                              deploymentWriteProbePassed: true,
                                              rollbackProbePassed: true,
                                              ownershipGuardProbePassed: true)
        XCTAssertFalse(PrivilegeReadinessEvaluator.evaluate(.filterKitHelper, evidence: evidence).canPerformFileTransaction)
        evidence.helperPeerAuthenticated = true
        XCTAssertTrue(PrivilegeReadinessEvaluator.evaluate(.filterKitHelper, evidence: evidence).canPerformFileTransaction)
    }

    func testReadOnlyFileDescriptorRejectsSymlinkAndReportsRegularFileSize() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("payload.dylib")
        try Data([1, 2, 3, 4]).write(to: file)
        let access = LocalPluginFileAccess()
        let opened = try access.openReadOnlyRegularFile(file)
        XCTAssertEqual(opened.byteCount, 4)
        access.closeFileDescriptor(opened.descriptor)

        let link = directory.appendingPathComponent("linked.dylib")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try access.openReadOnlyRegularFile(link))
    }
}
