import XCTest
import FilterKitPlatformImplementations

final class ElleKitDeploymentDirectoryResolverTests: XCTestCase {
    func testRootlessPrefersActiveTweakInjectDirectory() throws {
        let root = temporaryDirectory()
        let preferred = root.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        let fallback = root.appendingPathComponent("Library/MobileSubstrate/DynamicLibraries", isDirectory: true)
        try FileManager.default.createDirectory(at: preferred, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        let resolver = ElleKitDeploymentDirectoryResolver(
            rootlessJailbreakRoot: { root.path }, rootHideJBRootPath: { _ in nil })
        let result = try resolver.resolveRootless()
        XCTAssertEqual(result.environment, .rootless)
        XCTAssertEqual(result.path, preferred.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    func testRootlessUsesCompatibilityDirectoryOnlyWhenPreferredIsAbsent() throws {
        let root = temporaryDirectory()
        let fallback = root.appendingPathComponent("Library/MobileSubstrate/DynamicLibraries", isDirectory: true)
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        let resolver = ElleKitDeploymentDirectoryResolver(
            rootlessJailbreakRoot: { root.path }, rootHideJBRootPath: { _ in nil })
        XCTAssertEqual(try resolver.resolveRootless().path, fallback.path)
    }

    func testRootHideUsesRuntimeConvertedPathAndDoesNotReuseRootlessCandidates() throws {
        let root = temporaryDirectory()
        let target = root.appendingPathComponent("var/jb/Library/MobileSubstrate/DynamicLibraries", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let resolver = ElleKitDeploymentDirectoryResolver(
            rootlessJailbreakRoot: { nil }, rootHideJBRootPath: { path in
                path == "/Library/MobileSubstrate/DynamicLibraries" ? target.path : nil
            })
        let result = try resolver.resolveRootHide()
        XCTAssertEqual(result.environment, .rootHide)
        XCTAssertEqual(result.path, target.path)
        XCTAssertTrue(result.resolution.contains("libroothide"))
    }

    func testInvalidRootAndTraversalAreRejected() {
        let invalid = ElleKitDeploymentDirectoryResolver(
            rootlessJailbreakRoot: { "/var/jb/../private" }, rootHideJBRootPath: { _ in nil })
        XCTAssertThrowsError(try invalid.resolveRootless())
        let traversal = ElleKitDeploymentDirectoryResolver(
            rootlessJailbreakRoot: { nil }, rootHideJBRootPath: { _ in "/var/jb/../private" })
        XCTAssertThrowsError(try traversal.resolveRootHide())
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fk-ellekit-\(UUID().uuidString)", isDirectory: true)
    }
}
