import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum DeploymentPathInspectionError: Error, Sendable, Equatable {
    case invalidAbsolutePath
    case rootUnavailable
    case pathEscapesRoot
    case symbolicLinkComponent
    case nonDirectoryParent
    case unexpectedDestinationType
}

/// Performs an lstat walk without resolving symlinks. This is a preflight guard, not a substitute
/// for descriptor-relative openat/renameat operations inside the privileged worker.
public struct NoFollowDeploymentPathInspector: Sendable {
    public init() {}

    public func inspect(destination: URL, beneath deploymentRoot: URL, allowExistingRegularFile: Bool = false) throws {
        let root = deploymentRoot.standardizedFileURL.path
        let target = destination.standardizedFileURL.path
        guard isNormalizedAbsolute(root), isNormalizedAbsolute(target) else {
            throw DeploymentPathInspectionError.invalidAbsolutePath
        }
        let prefix = root == "/" ? "/" : (root.hasSuffix("/") ? root : root + "/")
        guard target == root || target.hasPrefix(prefix) else { throw DeploymentPathInspectionError.pathEscapesRoot }

        var rootInfo = stat()
        guard root.withCString({ lstat($0, &rootInfo) }) == 0,
              (rootInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw DeploymentPathInspectionError.rootUnavailable
        }

        let relative = target == root ? "" : String(target.dropFirst(prefix.count))
        let components = relative.split(separator: "/").map(String.init)
        var current = root
        for (index, component) in components.enumerated() {
            current = URL(fileURLWithPath: current, isDirectory: true).appendingPathComponent(component).path
            var info = stat()
            guard current.withCString({ lstat($0, &info) }) == 0 else {
                // Missing final destination is acceptable; missing parents are not.
                if index == components.count - 1 && errno == ENOENT { return }
                throw DeploymentPathInspectionError.nonDirectoryParent
            }
            let type = info.st_mode & mode_t(S_IFMT)
            guard type != mode_t(S_IFLNK) else { throw DeploymentPathInspectionError.symbolicLinkComponent }
            if index < components.count - 1 {
                guard type == mode_t(S_IFDIR) else { throw DeploymentPathInspectionError.nonDirectoryParent }
            } else if allowExistingRegularFile {
                guard type == mode_t(S_IFREG) else { throw DeploymentPathInspectionError.unexpectedDestinationType }
            } else {
                throw DeploymentPathInspectionError.unexpectedDestinationType
            }
        }
    }

    private func isNormalizedAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0") && !path.split(separator: "/").contains("..") &&
        URL(fileURLWithPath: path).standardizedFileURL.path == path
    }
}
