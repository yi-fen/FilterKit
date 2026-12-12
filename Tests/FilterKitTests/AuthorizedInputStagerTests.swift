import XCTest
@testable import FilterKitCore

final class AuthorizedInputStagerTests: XCTestCase {
    func testStagesDylibAndMatchingPlistIntoOneWorkspace() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dylib = root.appendingPathComponent("Demo.dylib")
        let plist = root.appendingPathComponent("Demo.plist")
        try Data([1, 2, 3, 4]).write(to: dylib)
        try Data("plist".utf8).write(to: plist)

        let stager = AuthorizedInputStager(temporaryDirectory: root.appendingPathComponent("tmp", isDirectory: true))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        let staged = try stager.stage(dylib)

        XCTAssertNotEqual(staged.primaryURL, dylib)
        XCTAssertEqual(staged.primaryURL.lastPathComponent, "Demo.dylib")
        XCTAssertEqual(staged.companionURL?.lastPathComponent, "Demo.plist")
        XCTAssertEqual(try Data(contentsOf: staged.primaryURL), Data([1, 2, 3, 4]))
        XCTAssertEqual(try Data(contentsOf: staged.companionURL!), Data("plist".utf8))
        XCTAssertEqual(staged.primaryURL.deletingLastPathComponent(), staged.companionURL?.deletingLastPathComponent())
        XCTAssertNotNil(staged.workspaceURL)
        if let workspace = staged.workspaceURL { try FileManager.default.removeItem(at: workspace) }
    }

    func testReusesFilterKitOwnedTemporaryInputWithoutAnotherCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let owned = root.appendingPathComponent("FilterKit-ZIP-test", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try Data("FilterKit Authorized Workspace v1\\n".utf8)
            .write(to: owned.appendingPathComponent(".filterkit-workspace"))
        defer { try? FileManager.default.removeItem(at: root) }
        let input = owned.appendingPathComponent("package.deb")
        try Data("deb".utf8).write(to: input)

        let staged = try AuthorizedInputStager(temporaryDirectory: root).stage(input)
        XCTAssertEqual(staged.primaryURL, input)
        XCTAssertNil(staged.workspaceURL)
    }

    func testRejectsSymbolicLinkInput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target.deb")
        let link = root.appendingPathComponent("link.deb")
        try Data("deb".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try AuthorizedInputStager().stage(link))
    }

    func testDoesNotReuseDirectoryBasedOnlyOnPrefix() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let lookalike = root.appendingPathComponent("FilterKit-Input-untrusted", isDirectory: true)
        try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = lookalike.appendingPathComponent("package.deb")
        try Data("deb".utf8).write(to: input)
        let staged = try AuthorizedInputStager(temporaryDirectory: root).stage(input)
        XCTAssertNotEqual(staged.primaryURL, input)
        XCTAssertNotNil(staged.workspaceURL)
        if let workspace = staged.workspaceURL { try FileManager.default.removeItem(at: workspace) }
    }

    func testExpiredWorkspaceCleanupRequiresMarkerAndAge() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let owned = root.appendingPathComponent("FilterKit-Input-expired", isDirectory: true)
        let untrusted = root.appendingPathComponent("FilterKit-Input-untrusted", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: untrusted, withIntermediateDirectories: true)
        try Data("FilterKit Authorized Workspace v1\\n".utf8)
            .write(to: owned.appendingPathComponent(".filterkit-workspace"))
        let old = Date(timeIntervalSinceNow: -48 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: owned.path)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: untrusted.path)
        defer { try? FileManager.default.removeItem(at: root) }
        let removed = AuthorizedInputStager(temporaryDirectory: root)
            .removeExpiredWorkspaces(olderThan: 24 * 60 * 60)
        XCTAssertEqual(removed, [owned])
        XCTAssertTrue(FileManager.default.fileExists(atPath: untrusted.path))
    }
    func testExpiredCleanupSkipsWorkspaceWithActiveLease() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("FilterKit-Input-active", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("FilterKit Authorized Workspace v1\\n".utf8)
            .write(to: workspace.appendingPathComponent(".filterkit-workspace"))
        let lease = try WorkspaceLease.acquire(in: workspace)
        let old = Date(timeIntervalSinceNow: -48 * 60 * 60)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: workspace.path)
        defer {
            withExtendedLifetime(lease) {}
            try? FileManager.default.removeItem(at: root)
        }

        let removed = AuthorizedInputStager(temporaryDirectory: root)
            .removeExpiredWorkspaces(olderThan: 24 * 60 * 60)
        XCTAssertTrue(removed.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
    }


    func testWorkspaceLeasePreventsConcurrentConsumerAndReleasesAfterOwnerEnds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("FilterKit-Input-exclusive", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("FilterKit Authorized Workspace v1\n".utf8)
            .write(to: workspace.appendingPathComponent(".filterkit-workspace"))
        defer { try? FileManager.default.removeItem(at: root) }

        var owner: WorkspaceLease? = try WorkspaceLease.acquire(in: workspace)
        XCTAssertThrowsError(try WorkspaceLease.acquire(in: workspace))
        owner = nil
        let nextOwner = try WorkspaceLease.acquire(in: workspace)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.path))
        withExtendedLifetime(nextOwner) {}
    }

    func testLeaseOwnerCanRemoveWorkspaceWhileLeaseIsHeld() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("FilterKit-Input-owned", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("FilterKit Authorized Workspace v1\n".utf8)
            .write(to: workspace.appendingPathComponent(".filterkit-workspace"))
        defer { try? FileManager.default.removeItem(at: root) }

        let lease = try WorkspaceLease.acquire(in: workspace)
        XCTAssertTrue(lease.removeWorkspace())
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.path))
    }

}
