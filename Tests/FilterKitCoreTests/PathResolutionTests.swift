import XCTest
@testable import FilterKitCore

final class PathResolutionTests: XCTestCase {
    func testRootHideProviderUsesOptionalConversionCapability() throws {
        let provider = RootHidePathProvider { path in "/private/jbroot" + path }
        let result = try PathResolver(providers: [provider]).resolve(relativePath: "/usr/lib/TweakInject")
        XCTAssertEqual(result.path, "/private/jbroot/usr/lib/TweakInject")
        XCTAssertEqual(result.source, .rootHideRuntimeSymbol)
    }

    func testLibJailbreakProviderJoinsActualRoot() throws {
        let provider = LibJailbreakPathProvider { "/var/containers/Bundle/Application/.jbroot-demo" }
        let result = try PathResolver(providers: [provider]).resolve(relativePath: "/usr/bin/dpkg")
        XCTAssertEqual(result.path, "/var/containers/Bundle/Application/.jbroot-demo/usr/bin/dpkg")
        XCTAssertEqual(result.source, .dopamineJailbreakRootSymbol)
    }

    func testUnavailablePreferredProviderFallsThroughWithoutDisablingResolver() throws {
        let unavailable = RootHidePathProvider { _ in nil }
        let available = LibJailbreakPathProvider { "/actual/jbroot" }
        let result = try PathResolver(providers: [unavailable, available]).resolve(relativePath: "/usr/bin/dpkg")
        XCTAssertEqual(result.path, "/actual/jbroot/usr/bin/dpkg")
    }

    func testRejectsTraversal() {
        let provider = LibJailbreakPathProvider { "/actual/jbroot" }
        XCTAssertThrowsError(try PathResolver(providers: [provider]).resolve(relativePath: "/../../private"))
    }

    func testRejectsProviderOutputWithTraversal() {
        let provider = RootHidePathProvider { _ in "/actual/jbroot/../../private" }
        XCTAssertThrowsError(try PathResolver(providers: [provider]).resolve(relativePath: "/usr/bin/dpkg"))
    }

    func testPathResolutionDoesNotImplyWritePermission() {
        let checker = POSIXPathAccessChecker()
        let report = checker.inspect(path: "/definitely-not-a-filterkit-path")
        XCTAssertFalse(report.exists)
        XCTAssertFalse(report.readable)
        XCTAssertFalse(report.writable)
    }

    func testFilesystemProbeUsesOnlyExplicitCandidates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = root.appendingPathComponent("usr/bin/tool")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("test".utf8).write(to: target)

        let provider = FilesystemProbePathProvider(candidateRoots: [root.path])
        let result = try PathResolver(providers: [provider]).resolve(relativePath: "/usr/bin/tool")
        XCTAssertEqual(result.path, target.path)
        XCTAssertEqual(result.source, .filesystemProbe)
    }

    func testEmptyProviderListIsReportedExplicitly() {
        XCTAssertThrowsError(try PathResolver(providers: []).resolve(relativePath: "/usr/bin/dpkg")) { error in
            XCTAssertEqual(error as? PathResolutionError, .noProviderAvailable)
        }
    }
}
