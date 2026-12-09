import XCTest
@testable import FilterKitCore

final class DPKGPackageOwnershipResolverTests: XCTestCase {
    func testParsesPackageWithArchitectureQualifierAndExactPath() {
        let path = "/var/jb/usr/lib/TweakInject/Example.dylib"
        let output = "tweak.example:iphoneos-arm64: \(path)\n"
        XCTAssertEqual(DPKGPackageOwnershipResolver.parseOwners(output)[path], "tweak.example:iphoneos-arm64")
    }

    func testParsesMultipleOwnedPaths() {
        let output = "pkg.one: /path/one\npkg.two: /path/two\n"
        let owners = DPKGPackageOwnershipResolver.parseOwners(output)
        XCTAssertEqual(owners["/path/one"], "pkg.one")
        XCTAssertEqual(owners["/path/two"], "pkg.two")
    }

    func testParsesPackageVersions() {
        let versions = DPKGPackageOwnershipResolver.parsePackageVersions("pkg.one:arm64\t1.2.3\npkg.two\t4.5\n")
        XCTAssertEqual(versions["pkg.one:arm64"], "1.2.3")
        XCTAssertEqual(versions["pkg.two"], "4.5")
    }

    func testRejectsUnrecognizedOutput() {
        XCTAssertTrue(DPKGPackageOwnershipResolver.parseOwners("no matching package found").isEmpty)
    }

    func testParsesDebControlFieldsIncludingPackageVersionAndArchitecture() {
        let fields = DPKGInstaller.parseControlFields("Package: tweak.example\nVersion: 2.4.1\nArchitecture: iphoneos-arm64\n")
        XCTAssertEqual(fields["Package"], "tweak.example")
        XCTAssertEqual(fields["Version"], "2.4.1")
        XCTAssertEqual(fields["Architecture"], "iphoneos-arm64")
    }

    func testParsesDpkgDebPayloadPaths() {
        let paths = DPKGInstaller.parsePayloadPaths("-rw-r--r-- root/root 123 2026-12-09 10:00 ./usr/lib/TweakInject/Example.dylib\n-rw-r--r-- root/root 45 2026-12-09 10:00 ./usr/lib/TweakInject/Example.plist\n")
        XCTAssertEqual(paths, ["/usr/lib/TweakInject/Example.dylib", "/usr/lib/TweakInject/Example.plist"])
    }

    func testDoesNotTreatDpkgDiversionNoticeAsPackageOwner() {
        XCTAssertTrue(DPKGPackageOwnershipResolver.parseOwners("diversion by old.pkg from: /usr/lib/example.dylib").isEmpty)
    }
}
