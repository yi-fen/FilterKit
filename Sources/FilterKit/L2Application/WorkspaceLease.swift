import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Advisory workspace lease. A live installer holds a shared lock; expiry cleanup
/// requires a non-blocking exclusive lock, so it cannot remove an active workspace.
final class WorkspaceLease: @unchecked Sendable {
    private let descriptor: Int32
    let workspaceURL: URL
    private var removed = false
    private init(descriptor: Int32, workspaceURL: URL) {
        self.descriptor = descriptor
        self.workspaceURL = workspaceURL.standardizedFileURL
    }

    static func acquire(in workspace: URL) throws -> WorkspaceLease {
        let path = workspace.appendingPathComponent(".filterkit-lease").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw PluginInstallError.commandFailed("无法创建暂存工作区租约") }
        // An installer owns its workspace exclusively. A second import cannot
        // consume or clean the same snapshot concurrently.
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            _ = close(fd)
            throw PluginInstallError.commandFailed("暂存工作区正在被其他安装任务使用")
        }
        return WorkspaceLease(descriptor: fd, workspaceURL: workspace)
    }

    /// Removes this workspace while its exclusive lease is still held.
    /// The directory cannot be acquired by another installer or the expiry cleaner.
    @discardableResult
    func removeWorkspace(fileManager: FileManager = .default) -> Bool {
        guard !removed else { return true }
        do {
            try fileManager.removeItem(at: workspaceURL)
            removed = true
            return true
        } catch {
            return false
        }
    }

    static func removeIfExpired(_ workspace: URL, fileManager: FileManager, olderThan age: TimeInterval,
                                now: Date) -> Bool {
        let marker = workspace.appendingPathComponent(".filterkit-workspace")
        let lock = workspace.appendingPathComponent(".filterkit-lease")
        guard let markerValues = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              markerValues.isRegularFile == true, markerValues.isSymbolicLink != true,
              (try? Data(contentsOf: marker)) == Data("FilterKit Authorized Workspace v1\\n".utf8),
              let values = try? workspace.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              values.isDirectory == true, values.isSymbolicLink != true,
              let modified = values.contentModificationDate, now.timeIntervalSince(modified) >= age else { return false }
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        defer { _ = flock(fd, LOCK_UN) }
        return (try? fileManager.removeItem(at: workspace)) != nil
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
    }
}
