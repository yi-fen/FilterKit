import XCTest
import FilterKitPlatformAbstraction

final class Persona99RuntimeProbeTests: XCTestCase {
    func testOnlyVerifiedUIDAndGIDZeroCountsAsRootIdentity() {
        let verified = Persona99ProcessIdentity(
            spawnError: 0, childExitStatus: 0, effectiveUID: 0, effectiveGID: 0,
            rawOutput: "uid=0(root) gid=0(wheel) groups=0(wheel)\n"
        )
        XCTAssertTrue(verified.verifiedRootIdentity)

        let ordinaryUser = Persona99ProcessIdentity(
            spawnError: 0, childExitStatus: 0, effectiveUID: 501, effectiveGID: 501,
            rawOutput: "uid=501(mobile) gid=501(mobile)\n"
        )
        XCTAssertFalse(ordinaryUser.verifiedRootIdentity)
    }

    func testSpawnFailureNeverCountsAsRootIdentity() {
        let failed = Persona99ProcessIdentity(
            spawnError: 13, childExitStatus: -1, effectiveUID: nil, effectiveGID: nil,
            rawOutput: ""
        )
        XCTAssertFalse(failed.verifiedRootIdentity)
    }
}
