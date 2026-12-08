import XCTest
import Foundation
import FilterKitPlatformAbstraction
@testable import FilterKitPlatformImplementations

final class AtomicDeploymentFilePromoterTests: XCTestCase {
    func testSameVolumePromotionUsesAtomicMoveWithoutCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FKPromoter-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("stage", isDirectory: true)
        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDir.appendingPathComponent("Plugin.dylib")
        let target = targetDir.appendingPathComponent("Plugin.dylib")
        let bytes = Data(repeating: 0xA5, count: 512 * 1024)
        try bytes.write(to: source)

        let result = try AtomicDeploymentFilePromoter().promote(stagedFile: source, to: target)
        XCTAssertEqual(result, .atomicPublishWithoutCopy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testVerifiedCopyPathPublishesOnlyVerifiedDestinationAndRemovesSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FKPromoter-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("stage", isDirectory: true)
        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDir.appendingPathComponent("Plugin.dylib")
        let target = targetDir.appendingPathComponent("Plugin.dylib")
        let bytes = Data((0..<700_000).map { UInt8($0 % 251) })
        try bytes.write(to: source)

        let result = try AtomicDeploymentFilePromoter().promote(stagedFile: source, to: target, forceVerifiedCopy: true)
        XCTAssertEqual(result, .verifiedCopy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: targetDir.path)
        XCTAssertEqual(leftovers, ["Plugin.dylib"])
    }

    func testPromotionNeverOverwritesExistingDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FKPromoter-\(UUID().uuidString)", isDirectory: true)
        let sourceDir = root.appendingPathComponent("stage", isDirectory: true)
        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = sourceDir.appendingPathComponent("Plugin.dylib")
        let target = targetDir.appendingPathComponent("Plugin.dylib")
        try Data([1, 2, 3]).write(to: source)
        try Data([9, 8, 7]).write(to: target)

        XCTAssertThrowsError(try AtomicDeploymentFilePromoter().promote(stagedFile: source, to: target))
        XCTAssertEqual(try Data(contentsOf: target), Data([9, 8, 7]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}
