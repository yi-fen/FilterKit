import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

final class DeploymentOwnershipAndWorkerTests: XCTestCase {
    func testDpkgParserMatchesExactPathAndPackage() {
        let parser = DpkgQueryOwnershipParser()
        let result = parser.owners(in: "mobilesubstrate:iphoneos-arm: /var/jb/usr/lib/TweakInject/Example.dylib\n",
                                   for: "/var/jb/usr/lib/TweakInject/Example.dylib", querySucceeded: true)
        XCTAssertEqual(result, .ownedByPackage("mobilesubstrate:iphoneos-arm"))
    }

    func testDpkgParserDoesNotTreatFailedQueryAsUnowned() {
        let parser = DpkgQueryOwnershipParser()
        XCTAssertEqual(parser.owners(in: "", for: "/var/jb/file", querySucceeded: false), .unknown)
    }

    func testDpkgParserDetectsAmbiguousOwnership() {
        let parser = DpkgQueryOwnershipParser()
        let result = parser.owners(in: "pkg-a: /var/jb/file\npkg-b: /var/jb/file\n",
                                   for: "/var/jb/file", querySucceeded: true)
        XCTAssertEqual(result, .ambiguous(["pkg-a", "pkg-b"]))
    }

    func testOwnershipPolicyOnlyAllowsUnownedCreateAndMatchingClaimReplace() {
        let policy = FilterKitOwnershipPolicy()
        let id = UUID()
        let path = "/var/jb/usr/lib/TweakInject/Test.dylib"
        XCTAssertTrue(policy.mayCreate(at: path, existingOwnership: .unowned))
        XCTAssertFalse(policy.mayCreate(at: path, existingOwnership: .unknown))
        let claim = FilterKitOwnedFileClaim(absolutePath: path, transactionID: id, sha256: String(repeating: "a", count: 64))
        XCTAssertTrue(policy.mayReplace(at: path, existingOwnership: .ownedByFilterKit(transactionID: id), expectedTransactionID: id, claim: claim))
        XCTAssertFalse(policy.mayReplace(at: path, existingOwnership: .ownedByPackage("mobilesubstrate"), expectedTransactionID: id, claim: claim))
    }

    func testWorkerValidatorAllowsOnlyKnownPairWithinDeploymentRoot() throws {
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .preparePair, environment: "rootless",
            deploymentRoot: "/var/jb", dylibFilename: "Example.dylib", plistFilename: "Example.plist",
            stagedDylibPath: "/var/mobile/tmp/Example.dylib", stagedPlistPath: "/var/mobile/tmp/Example.plist",
            destinationDirectory: "/var/jb/usr/lib/TweakInject")
        XCTAssertNoThrow(try PluginPairWorkerRequestValidator().validate(request))
    }

    func testWorkerValidatorRejectsPathTraversalAndMismatchedPair() {
        let request = PluginPairWorkerRequest(transactionID: UUID(), operation: .publishPair, environment: "rootless",
            deploymentRoot: "/var/jb", dylibFilename: "../evil.dylib", plistFilename: "Other.plist",
            stagedDylibPath: "/tmp/a.dylib", stagedPlistPath: "/tmp/Other.plist",
            destinationDirectory: "/var/jb/usr/lib/TweakInject")
        XCTAssertThrowsError(try PluginPairWorkerRequestValidator().validate(request))
    }

    func testDpkgOwnershipProviderUsesTrustedQueryResult() async {
        let provider = DpkgOwnershipSnapshotProvider { path in
            DpkgOwnershipQueryResult(output: "apt-package: \(path)\n", succeeded: true)
        }
        let result = await provider.ownership(of: "/var/jb/owned-file")
        XCTAssertEqual(result, .ownedByPackage("apt-package"))
    }

    func testPathInspectorRejectsSymlinkedParentComponent() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let realRoot = base.appendingPathComponent("real", isDirectory: true)
        let linkRoot = base.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realRoot)
        defer { try? FileManager.default.removeItem(at: base) }
        XCTAssertThrowsError(try NoFollowDeploymentPathInspector().inspect(
            destination: linkRoot.appendingPathComponent("Plugin.dylib"), beneath: linkRoot))
    }

    func testPathInspectorRejectsDestinationOutsideRoot() {
        XCTAssertThrowsError(try NoFollowDeploymentPathInspector().inspect(
            destination: URL(fileURLWithPath: "/tmp/escape.dylib"),
            beneath: URL(fileURLWithPath: "/var/jb/usr/lib/TweakInject")))
    }
}
