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

    func testRejectsMalformedIdentityOutput() {
        XCTAssertNil(RootExecutionIdentity.parse(uidOutput: "uid=0(root)", gidOutput: "0"))
        XCTAssertNil(RootExecutionIdentity.parse(uidOutput: "0", gidOutput: ""))
    }
}

