import XCTest
import FilterKitPlatformAbstraction

final class PluginPairWorkerIdentityPolicyTests: XCTestCase {
    private func evidence(parentVerified: Bool = true, signatureInspected: Bool = true,
                          uid: UInt32 = 0, gid: UInt32 = 0) -> PluginPairWorkerSignatureEvidence {
        PluginPairWorkerSignatureEvidence(signingIdentifier: "com.filterkit.app",
                                          signingTeamIdentifier: nil,
                                          signatureInspected: signatureInspected,
                                          effectiveUID: uid, effectiveGID: gid,
                                          parentIdentityVerified: parentVerified)
    }

    func testAcceptsOnlyCompleteWorkerAndParentIdentityEvidence() throws {
        let identity = try PluginPairWorkerIdentityPolicy.evaluate(
            evidence(), expectedSigningIdentifier: "com.filterkit.app", expectedTeamIdentifier: nil
        )
        XCTAssertTrue(identity.transportPeerVerified)
        XCTAssertEqual(identity.effectiveUID, 0)
    }

    func testRejectsUnverifiedParentEvenWhenWorkerSignatureAndRootIdentityPass() {
        XCTAssertThrowsError(try PluginPairWorkerIdentityPolicy.evaluate(
            evidence(parentVerified: false), expectedSigningIdentifier: "com.filterkit.app",
            expectedTeamIdentifier: nil
        )) { XCTAssertEqual($0 as? AuthenticatedWorkerError, .untrustedPeer) }
    }

    func testRejectsUninspectedWorkerSignature() {
        XCTAssertThrowsError(try PluginPairWorkerIdentityPolicy.evaluate(
            evidence(signatureInspected: false), expectedSigningIdentifier: "com.filterkit.app",
            expectedTeamIdentifier: nil
        )) { XCTAssertEqual($0 as? AuthenticatedWorkerError, .wrongSigningIdentity) }
    }

    func testRejectsUnexpectedSigningIdentifier() {
        let value = PluginPairWorkerSignatureEvidence(signingIdentifier: "untrusted.binary",
                                                      signatureInspected: true, effectiveUID: 0,
                                                      effectiveGID: 0, parentIdentityVerified: true)
        XCTAssertThrowsError(try PluginPairWorkerIdentityPolicy.evaluate(
            value, expectedSigningIdentifier: "com.filterkit.app", expectedTeamIdentifier: nil
        )) { XCTAssertEqual($0 as? AuthenticatedWorkerError, .wrongSigningIdentity) }
    }

    func testRejectsNonRootWorkerIdentity() {
        XCTAssertThrowsError(try PluginPairWorkerIdentityPolicy.evaluate(
            evidence(uid: 501), expectedSigningIdentifier: "com.filterkit.app", expectedTeamIdentifier: nil
        )) { XCTAssertEqual($0 as? AuthenticatedWorkerError, .insufficientPrivilege) }
    }
}


final class PluginPairWorkerKernelPeerPolicyTests: XCTestCase {
    private func evidence(pid: Int32 = 123, expectedPID: Int32 = 123, uid: UInt32 = 501,
                          path: String? = "/Applications/FilterKit.app/FilterKit",
                          expectedPath: String = "/Applications/FilterKit.app/FilterKit",
                          signed: Bool = true) -> PluginPairWorkerKernelPeerEvidence {
        PluginPairWorkerKernelPeerEvidence(peerPID: pid, expectedParentPID: expectedPID, peerUID: uid,
                                           peerGID: 501, executablePath: path, expectedExecutablePath: expectedPath,
                                           codeSignatureValid: signed)
    }

    func testAcceptsOnlyMatchingKernelPeerSnapshot() {
        XCTAssertTrue(PluginPairWorkerKernelPeerPolicy.evaluate(evidence()))
    }

    func testRejectsDifferentPeerPID() {
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(evidence(pid: 124)))
    }

    func testRejectsRootPeerAndUnsignedPeer() {
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(evidence(uid: 0)))
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(evidence(signed: false)))
        let invalidGroup = PluginPairWorkerKernelPeerEvidence(peerPID: 123, expectedParentPID: 123,
            peerUID: 501, peerGID: 0, executablePath: "/Applications/FilterKit.app/FilterKit",
            expectedExecutablePath: "/Applications/FilterKit.app/FilterKit", codeSignatureValid: true)
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(invalidGroup))
    }

    func testRejectsExecutablePathMismatchOrMissingPath() {
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(evidence(path: "/tmp/attacker")))
        XCTAssertFalse(PluginPairWorkerKernelPeerPolicy.evaluate(evidence(path: nil)))
    }
}

final class PluginPairWorkerProcessCodeIdentityPolicyTests: XCTestCase {
    private func evidence(
        pid: Int32 = 123, expectedPID: Int32 = 123,
        identifier: String? = "com.filterkit.app", expectedIdentifier: String = "com.filterkit.app",
        team: String? = "TEAM123", workerTeam: String? = "TEAM123",
        adHoc: Bool = false, workerAdHoc: Bool = false,
        entitlements: Bool = true, hash: String? = String(repeating: "a", count: 40),
        start: UInt64 = 123456, path: String? = "/Applications/FilterKit.app/FilterKit",
        expectedPath: String = "/Applications/FilterKit.app/FilterKit", signed: Bool = true
    ) -> PluginPairWorkerProcessCodeIdentityEvidence {
        PluginPairWorkerProcessCodeIdentityEvidence(
            peerPID: pid, expectedParentPID: expectedPID, peerUID: 501, peerGID: 501,
            executablePath: path, expectedExecutablePath: expectedPath,
            codeSignatureValid: signed, signingIdentifier: identifier,
            expectedSigningIdentifier: expectedIdentifier, teamIdentifier: team,
            workerTeamIdentifier: workerTeam, adHocSigned: adHoc,
            workerAdHocSigned: workerAdHoc, requiredEntitlementsVerified: entitlements,
            codeDirectoryHash: hash, processStartTime: start
        )
    }

    func testAcceptsMatchingKernelBoundSigningIdentityAndTeam() {
        XCTAssertTrue(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence()))
    }

    func testAcceptsOnlyExplicitlyAdHocPairWhenBothTeamIdentifiersAreAbsent() {
        XCTAssertTrue(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(
            evidence(team: nil, workerTeam: nil, adHoc: true, workerAdHoc: true)
        ))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(
            evidence(team: nil, workerTeam: nil, adHoc: false, workerAdHoc: false)
        ))
    }

    func testRejectsSigningIdentifierOrTeamMismatch() {
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(identifier: "attacker.app")))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(team: "TEAM-A", workerTeam: "TEAM-B")))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(team: nil, workerTeam: "TEAM123")))
    }

    func testRejectsMissingRequiredEntitlements() {
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(entitlements: false)))
    }

    func testRejectsMissingOrMalformedCDHashAndProcessStartIdentity() {
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(hash: nil)))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(hash: "xyz")))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(start: 0)))
    }

    func testRejectsWrongPIDPathOrInvalidKernelSignature() {
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(pid: 124)))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(path: "/tmp/other")))
        XCTAssertFalse(PluginPairWorkerProcessCodeIdentityPolicy.evaluate(evidence(signed: false)))
    }
}
