import XCTest
@testable import FilterKitCore

final class JailbreakPathTests: XCTestCase {
    func testRootlessPathIsResolvedThroughInjectedAdapter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = root.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = JailbreakPathProvider(
            librootTranslator: { logical in root.appendingPathComponent(String(logical.dropFirst())).path },
            rootHideTranslator: { _ in nil },
            rootfulEnabled: false,
            allowLegacyRootlessFallback: false)
        let resolved = try ElleKitLayoutResolver(paths: paths).resolve()
        XCTAssertEqual(resolved.physicalDirectory, target.path)
        XCTAssertEqual(resolved.environment, .unknown)
        XCTAssertEqual(resolved.logicalDirectory, "/usr/lib/TweakInject")
    }

    func testStandardRootlessPrefixIsIdentifiedWithoutBecomingGlobalPathPolicy() throws {
        let paths = JailbreakPathProvider(
            librootTranslator: { logical in "/var/jb" + logical },
            rootHideTranslator: { _ in nil },
            rootfulEnabled: false,
            allowLegacyRootlessFallback: false)
        let resolved = try XCTUnwrap(paths.resolve("/usr/lib/TweakInject"))
        XCTAssertEqual(resolved.physicalPath, "/var/jb/usr/lib/TweakInject")
        XCTAssertEqual(resolved.environment, .rootless)
        XCTAssertEqual(resolved.source, .librootAPI)
    }

    func testRootHideAdapterHasPriorityOverRootlessAdapter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = root.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = JailbreakPathProvider(
            librootTranslator: { _ in "/var/jb/usr/lib/TweakInject" },
            rootHideTranslator: { logical in root.appendingPathComponent(String(logical.dropFirst())).path },
            rootfulEnabled: false,
            allowLegacyRootlessFallback: false)
        let resolved = try ElleKitLayoutResolver(paths: paths).resolve()
        XCTAssertEqual(resolved.physicalDirectory, target.path)
        XCTAssertEqual(resolved.environment, .rootHide)
    }

    func testCompatibilityDirectoryIsFallbackWhenPrimaryTweakInjectIsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fallback = root.appendingPathComponent("Library/MobileSubstrate/DynamicLibraries", isDirectory: true)
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = JailbreakPathProvider(
            librootTranslator: { logical in
                if logical == "/usr/lib/TweakInject" { return root.appendingPathComponent("missing/TweakInject").path }
                return fallback.path
            },
            rootHideTranslator: { _ in nil },
            rootfulEnabled: false,
            allowLegacyRootlessFallback: false)
        let resolved = try ElleKitLayoutResolver(paths: paths).resolve()
        XCTAssertEqual(resolved.physicalDirectory, fallback.path)
        XCTAssertEqual(resolved.logicalDirectory, "/Library/MobileSubstrate/DynamicLibraries")
    }

    func testMobileSubstratePathIsOnlyReportedWhenItIsAliasOfElleKitDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let tweakInject = root.appendingPathComponent("usr/lib/TweakInject", isDirectory: true)
        let mobileSubstrate = root.appendingPathComponent("Library/MobileSubstrate", isDirectory: true)
        try FileManager.default.createDirectory(at: tweakInject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mobileSubstrate, withIntermediateDirectories: true)
        let alias = mobileSubstrate.appendingPathComponent("DynamicLibraries")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: tweakInject)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = JailbreakPathProvider(
            librootTranslator: { logical in root.appendingPathComponent(String(logical.dropFirst())).path },
            rootHideTranslator: { _ in nil },
            rootfulEnabled: false,
            allowLegacyRootlessFallback: false)
        let resolved = try ElleKitLayoutResolver(paths: paths).resolve()
        XCTAssertEqual(resolved.compatibilityAlias, alias.path)
    }
}
