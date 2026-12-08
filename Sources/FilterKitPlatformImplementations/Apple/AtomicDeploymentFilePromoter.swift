import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Moves a staged payload without a second data copy when source and destination share a volume.
/// Across volumes it copies in bounded chunks to a temporary sibling, verifies the copy byte-for-byte,
/// fsyncs, then atomically publishes it without replacing an existing destination. The caller must
/// serialize same-destination transactions and journal/rollback the dylib + plist as one plugin operation.
public struct AtomicDeploymentFilePromoter: DeploymentFilePromoting {
    private let bufferSize = 128 * 1024
    public init() {}

    public func promote(stagedFile: URL, to destination: URL) throws -> DeploymentFilePromotionResult {
        try promote(stagedFile: stagedFile, to: destination, forceVerifiedCopy: false)
    }

    /// Internal test seam for exercising the cross-volume path on a single-volume CI host.
    func promote(stagedFile: URL, to destination: URL, forceVerifiedCopy: Bool) throws -> DeploymentFilePromotionResult {
        let sourcePath = stagedFile.path
        let destinationPath = destination.path
        guard sourcePath != destinationPath else { throw DeploymentFilePromotionError.invalidDestination }

        var sourceInfo = stat()
        guard sourcePath.withCString({ lstat($0, &sourceInfo) }) == 0,
              (sourceInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw DeploymentFilePromotionError.invalidSource
        }
        var parentInfo = stat()
        let parentPath = destination.deletingLastPathComponent().path
        guard parentPath.withCString({ lstat($0, &parentInfo) }) == 0,
              (parentInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw DeploymentFilePromotionError.invalidDestination
        }
        guard !pathExists(destinationPath) else { throw DeploymentFilePromotionError.destinationAlreadyExists }

        if !forceVerifiedCopy && sourceInfo.st_dev == parentInfo.st_dev {
            // link() publishes the same inode atomically and fails with EEXIST instead of
            // replacing a concurrently-created destination. Unlinking the staged name then
            // completes the move without copying file contents.
            let linked = sourcePath.withCString { src in destinationPath.withCString { dst in link(src, dst) } }
            guard linked == 0 else {
                if errno == EEXIST { throw DeploymentFilePromotionError.destinationAlreadyExists }
                if errno == EXDEV { return try verifiedCopy(stagedFile: stagedFile, destination: destination, sourceMode: sourceInfo.st_mode) }
                throw DeploymentFilePromotionError.transferFailed
            }
            _ = sourcePath.withCString { unlink($0) }
            syncDirectory(parentPath)
            syncDirectory(stagedFile.deletingLastPathComponent().path)
            return .atomicPublishWithoutCopy
        }

        return try verifiedCopy(stagedFile: stagedFile, destination: destination, sourceMode: sourceInfo.st_mode)
    }

    private func verifiedCopy(stagedFile: URL, destination: URL, sourceMode: mode_t) throws -> DeploymentFilePromotionResult {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".filterkit-\(UUID().uuidString).partial")
        let sourceFD = stagedFile.path.withCString { open($0, O_RDONLY | O_NOFOLLOW) }
        guard sourceFD >= 0 else { throw DeploymentFilePromotionError.invalidSource }
        defer { _ = close(sourceFD) }
        var info = stat()
        guard fstat(sourceFD, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw DeploymentFilePromotionError.invalidSource
        }
        var destinationFD = temporary.path.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }
        guard destinationFD >= 0 else { throw DeploymentFilePromotionError.transferFailed }
        var committed = false
        defer {
            if destinationFD >= 0 { _ = close(destinationFD) }
            if !committed { _ = temporary.path.withCString { unlink($0) } }
        }

        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in read(sourceFD, raw.baseAddress, raw.count) }
            if count == 0 { break }
            guard count > 0 else { throw DeploymentFilePromotionError.transferFailed }
            var written = 0
            while written < count {
                let amount = buffer.withUnsafeBytes { raw in
                    write(destinationFD, raw.baseAddress!.advanced(by: written), count - written)
                }
                guard amount > 0 else { throw DeploymentFilePromotionError.transferFailed }
                written += amount
            }
        }
        guard fchmod(destinationFD, sourceMode & mode_t(0o777)) == 0, fsync(destinationFD) == 0 else {
            throw DeploymentFilePromotionError.transferFailed
        }
        _ = close(destinationFD)
        destinationFD = -1

        let verifyFD = temporary.path.withCString { open($0, O_RDONLY | O_NOFOLLOW) }
        guard verifyFD >= 0 else { throw DeploymentFilePromotionError.integrityCheckFailed }
        defer { _ = close(verifyFD) }
        guard lseek(sourceFD, 0, SEEK_SET) >= 0 else { throw DeploymentFilePromotionError.integrityCheckFailed }
        var sourceVerify = [UInt8](repeating: 0, count: bufferSize)
        var destinationVerify = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let sourceCount = sourceVerify.withUnsafeMutableBytes { raw in read(sourceFD, raw.baseAddress, raw.count) }
            let destinationCount = destinationVerify.withUnsafeMutableBytes { raw in read(verifyFD, raw.baseAddress, raw.count) }
            guard sourceCount >= 0, destinationCount >= 0, sourceCount == destinationCount else {
                throw DeploymentFilePromotionError.integrityCheckFailed
            }
            if sourceCount == 0 { break }
            guard sourceVerify[0..<sourceCount].elementsEqual(destinationVerify[0..<destinationCount]) else {
                throw DeploymentFilePromotionError.integrityCheckFailed
            }
        }
        let published = temporary.path.withCString { src in destination.path.withCString { dst in link(src, dst) } }
        guard published == 0 else {
            if errno == EEXIST { throw DeploymentFilePromotionError.destinationAlreadyExists }
            throw DeploymentFilePromotionError.transferFailed
        }
        let removedTemporaryName = temporary.path.withCString { unlink($0) } == 0
        committed = removedTemporaryName
        syncDirectory(destination.deletingLastPathComponent().path)
        // The final copy is now durable and verified. Only now release the staged source.
        guard stagedFile.path.withCString({ unlink($0) }) == 0 else {
            // Destination remains committed; workspace cleanup can remove the source later.
            return .verifiedCopy
        }
        syncDirectory(stagedFile.deletingLastPathComponent().path)
        return .verifiedCopy
    }

    private func pathExists(_ path: String) -> Bool {
        path.withCString { pointer in
            var info = stat()
            return lstat(pointer, &info) == 0
        }
    }

    private func syncDirectory(_ path: String) {
        let descriptor = path.withCString { open($0, O_RDONLY) }
        if descriptor >= 0 { _ = fsync(descriptor); _ = close(descriptor) }
    }
}
