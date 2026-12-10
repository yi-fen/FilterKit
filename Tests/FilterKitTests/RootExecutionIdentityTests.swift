import XCTest
@testable import FilterKitCore

final class RootExecutionIdentityTests: XCTestCase {
    func testParsesRootIdentityFromCommandOutput() {
        XCTAssertEqual(
            RootExecutionIdentity.parse(uidOutput: "0\n", gidOutput: "0\n"),
            RootExecutionIdentity(uid: 0, gid: 0)
        )
    }

    func testParsesNonRootIdentityWithoutPromotingIt() {
        XCTAssertEqual(
            RootExecutionIdentity.parse(uidOutput: "501\n", gidOutput: "501\n"),
            RootExecutionIdentity(uid: 501, gid: 501)
        )
    }

    func testParsesSingleInvocationBSDIdOutput() {
        XCTAssertEqual(
            RootExecutionIdentity.parse(idOutput: "uid=0(root) gid=0(wheel) groups=0(wheel),5(operator)"),
            RootExecutionIdentity(uid: 0, gid: 0)
        )
        XCTAssertEqual(
            RootExecutionIdentity.parse(idOutput: "uid=501(mobile) gid=501(mobile)"),
            RootExecutionIdentity(uid: 501, gid: 501)
        )
    }

    func testRejectsMalformedIdentityOutput() {
        XCTAssertNil(RootExecutionIdentity.parse(uidOutput: "uid=0(root)", gidOutput: "0"))
        XCTAssertNil(RootExecutionIdentity.parse(uidOutput: "0", gidOutput: ""))
    }
}

