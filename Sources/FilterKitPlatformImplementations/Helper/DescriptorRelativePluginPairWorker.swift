import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum DescriptorRelativeWorkerError: Error, Sendable, Equatable {
    case invalidRequest
    case unauthorized
    case packageOwnedDestination
    case cannotOpenPath(WorkerOpenFailure)
    case stagedFileNotRegular
    case destinationExists
    case publishFailed
    case pairMismatch
    case rollbackRefused
    case unsupportedOperation
}

/// Diagnostic carried when a descriptor-relative openat/open/dup fails. The raw errno,
/// failing component, stage, parent FD, logical path and process identity are preserved
/// instead of collapsing every open failure into an indistinguishable `cannotOpenPath`.
public struct WorkerOpenFailure: Sendable, Equatable {
    public let stage: String
    public let component: String
    public let directoryFD: Int32
    public let logicalPath: String
    public let errno: Int32
    public let uid: Int32
    public let gid: Int32

    public var category: String {
        switch errno {
        case ENOENT: return "notFound"
        case ENOTDIR: return "notDirectory"
        case EACCES, EPERM: return "permissionDenied"
        case ELOOP: return "symlinkRejected"
        case EINVAL: return "invalidArgument"
        default: return "unknown"
        }
    }

    public func describe() -> String {
        "stage=\(stage) category=\(category) errno=\(errno) \(String(cString: strerror(errno))) " +
        "component=\(component) fd=\(directoryFD) path=\(logicalPath) uid=\(uid) gid=\(gid)"
    }
}

/// Executes only the four fixed pair operations. All path traversal is descriptor-relative
/// and every component is opened with O_NOFOLLOW. The worker never replaces an existing file.
/// It must run inside an already-authorized worker process; this type does not grant privilege.
public struct DescriptorRelativePluginPairWorker: ConstrainedPluginPairWorker {
    private let configuredDeploymentRoot: String
    private let validator = PluginPairWorkerRequestValidator()
    private let ownershipProvider: any DpkgFileOwnershipProviding
    private let requestAuthorizer: any PluginPairWorkerRequestAuthorizing

    public init(deploymentRoot: URL,
                ownershipProvider: any DpkgFileOwnershipProviding,
                requestAuthorizer: any PluginPairWorkerRequestAuthorizing) {
        self.configuredDeploymentRoot = deploymentRoot.standardizedFileURL.path
        self.ownershipProvider = ownershipProvider
        self.requestAuthorizer = requestAuthorizer
    }

    public func perform(_ request: PluginPairWorkerRequest) async throws -> String {
        try validator.validate(request)
        guard await requestAuthorizer.authorize(request) else { throw DescriptorRelativeWorkerError.unauthorized }
        guard request.deploymentRoot == configuredDeploymentRoot else {
            throw DescriptorRelativeWorkerError.invalidRequest
        }

        let rootFD = try openRootDirectory(configuredDeploymentRoot, stage: "rootDirectory")
        if let rootInfo = fstatIdentity(rootFD) {
            printDiagnostic("[FilterKitWorker] rootAnchored dev=\(rootInfo.st_dev) ino=\(rootInfo.st_ino)")
        }
        defer { _ = close(rootFD) }
        let destinationFD = try openDirectoryBeneath(rootFD: rootFD, rootPath: configuredDeploymentRoot,
                                                     directoryPath: request.destinationDirectory)
        defer { _ = close(destinationFD) }
        let dylib = try openRegularFile(request.stagedDylibPath)
        defer { _ = close(dylib.fd); _ = close(dylib.parentFD) }
        let plist = try openRegularFile(request.stagedPlistPath)
        defer { _ = close(plist.fd); _ = close(plist.parentFD) }
        let dylibDestination = request.destinationDirectory + "/" + request.dylibFilename
        let plistDestination = request.destinationDirectory + "/" + request.plistFilename

        switch request.operation {
        case .handshake:
            throw DescriptorRelativeWorkerError.unsupportedOperation
        case .preparePair:
            try await requireUnowned(dylibDestination)
            try await requireUnowned(plistDestination)
            try ensureAbsent(request.dylibFilename, directoryFD: destinationFD)
            try ensureAbsent(request.plistFilename, directoryFD: destinationFD)
            return "prepared"
        case .publishPair:
            try await requireUnowned(dylibDestination)
            try await requireUnowned(plistDestination)
            try ensureAbsent(request.dylibFilename, directoryFD: destinationFD)
            try ensureAbsent(request.plistFilename, directoryFD: destinationFD)
            guard linkat(dylib.parentFD, dylib.basename, destinationFD, request.dylibFilename, 0) == 0 else {
                if errno == EEXIST { throw DescriptorRelativeWorkerError.destinationExists }
                throw DescriptorRelativeWorkerError.publishFailed
            }
            guard linkat(plist.parentFD, plist.basename, destinationFD, request.plistFilename, 0) == 0 else {
                _ = unlinkIfSameInode(name: request.dylibFilename, directoryFD: destinationFD, expected: dylib.info)
                if errno == EEXIST { throw DescriptorRelativeWorkerError.destinationExists }
                throw DescriptorRelativeWorkerError.publishFailed
            }
            guard fsync(destinationFD) == 0 else {
                _ = unlinkIfSameInode(name: request.plistFilename, directoryFD: destinationFD, expected: plist.info)
                _ = unlinkIfSameInode(name: request.dylibFilename, directoryFD: destinationFD, expected: dylib.info)
                throw DescriptorRelativeWorkerError.publishFailed
            }
            return "published"
        case .verifyPair:
            guard sameInode(name: request.dylibFilename, directoryFD: destinationFD, expected: dylib.info),
                  sameInode(name: request.plistFilename, directoryFD: destinationFD, expected: plist.info) else {
                throw DescriptorRelativeWorkerError.pairMismatch
            }
            return "verified"
        case .rollbackPair:
            // Never remove a path now claimed by DPKG, or a file that no longer matches the staged inode.
            try await requireUnowned(dylibDestination)
            try await requireUnowned(plistDestination)
            let dylibExists = exists(request.dylibFilename, directoryFD: destinationFD)
            let plistExists = exists(request.plistFilename, directoryFD: destinationFD)
            guard (!dylibExists || sameInode(name: request.dylibFilename, directoryFD: destinationFD, expected: dylib.info)),
                  (!plistExists || sameInode(name: request.plistFilename, directoryFD: destinationFD, expected: plist.info)) else {
                throw DescriptorRelativeWorkerError.rollbackRefused
            }
            let plistRemoved = unlinkIfSameInode(name: request.plistFilename, directoryFD: destinationFD, expected: plist.info)
            let dylibRemoved = unlinkIfSameInode(name: request.dylibFilename, directoryFD: destinationFD, expected: dylib.info)
            _ = plistRemoved; _ = dylibRemoved
            guard fsync(destinationFD) == 0 else { throw DescriptorRelativeWorkerError.rollbackRefused }
            return "rolledBack"
        }
    }

    private func printDiagnostic(_ message: String) {
        print(message)
        _ = message.withCString { fputs($0, stderr) }
        _ = "\n".withCString { fputs($0, stderr) }
    }

    private func makeFailure(stage: String, component: String, fd: Int32, path: String, code: Int32) -> WorkerOpenFailure {
        WorkerOpenFailure(stage: stage, component: component, directoryFD: fd, logicalPath: path,
                          errno: code, uid: Int32(getuid()), gid: Int32(getgid()))
    }

    private func openFailed(_ failure: WorkerOpenFailure) -> DescriptorRelativeWorkerError {
        printDiagnostic("[FilterKitWorker] cannotOpenPath \(failure.describe())")
        return .cannotOpenPath(failure)
    }

    // Route C: the trusted deployment root (and the staged-file parent, which is a sibling
    // outside the root subtree) is opened once, after authorization, by an absolute path
    // that may follow system layout links such as /var -> /private/var. Below this anchored
    // FD, every component is still opened relative with openat(O_NOFOLLOW).
    private func openRootDirectory(_ absolutePath: String, stage: String) throws -> Int32 {
        guard absolutePath.hasPrefix("/"), !absolutePath.contains("..") else { throw DescriptorRelativeWorkerError.invalidRequest }
        printDiagnostic("[FilterKitWorker] openRootDirectory stage=\(stage) path=\(absolutePath)")
        let fd = open(absolutePath, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else {
            throw openFailed(makeFailure(stage: stage, component: Self.basename(absolutePath), fd: -1,
                                          path: absolutePath, code: errno))
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            _ = close(fd)
            throw openFailed(makeFailure(stage: stage, component: Self.basename(absolutePath), fd: -1,
                                          path: absolutePath, code: ENOTDIR))
        }
        return fd
    }

    private static func basename(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private func fstatIdentity(_ fd: Int32) -> stat? {
        var info = stat()
        return fstat(fd, &info) == 0 ? info : nil
    }

    private func openDirectoryBeneath(rootFD: Int32, rootPath: String, directoryPath: String) throws -> Int32 {
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        let relative = directoryPath == rootPath ? "" : String(directoryPath.dropFirst(prefix.count))
        guard directoryPath == rootPath || directoryPath.hasPrefix(prefix) else { throw DescriptorRelativeWorkerError.invalidRequest }
        let duplicate = dup(rootFD)
        guard duplicate >= 0 else {
            throw openFailed(makeFailure(stage: "destinationDirectory", component: "(dup rootFD)",
                                                    fd: rootFD, path: directoryPath, code: errno))
        }
        return try descend(fd: duplicate, stage: "destinationDirectory", basePath: directoryPath,
                           components: relative.isEmpty ? [] : relative.split(separator: "/").map(String.init))
    }

    private func descend(fd initialFD: Int32, stage: String, basePath: String, components: [String]) throws -> Int32 {
        var current = initialFD
        for component in components {
            let next = component.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard next >= 0 else {
                _ = close(current)
                throw openFailed(makeFailure(stage: stage, component: component, fd: current,
                                                       path: basePath, code: errno))
            }
            _ = close(current)
            current = next
        }
        return current
    }

    private func openRegularFile(_ absolutePath: String) throws -> (fd: Int32, parentFD: Int32, basename: String, info: stat) {
        guard absolutePath.hasPrefix("/"), !absolutePath.split(separator: "/").contains("..") else {
            throw DescriptorRelativeWorkerError.invalidRequest
        }
        let components = absolutePath.split(separator: "/").map(String.init)
        guard let basename = components.last, !basename.isEmpty else { throw DescriptorRelativeWorkerError.invalidRequest }
        let parentPath = "/" + components.dropLast().joined(separator: "/")
        let parentFD = try openRootDirectory(parentPath, stage: "stagedFileParent")
        let fd = basename.withCString { openat(parentFD, $0, O_RDONLY | O_NOFOLLOW) }
        guard fd >= 0 else {
            _ = close(parentFD)
            throw openFailed(makeFailure(stage: "stagedFile", component: basename, fd: parentFD,
                                                   path: absolutePath, code: errno))
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            _ = close(fd); _ = close(parentFD); throw DescriptorRelativeWorkerError.stagedFileNotRegular
        }
        return (fd, parentFD, basename, info)
    }

    private func requireUnowned(_ path: String) async throws {
        guard await ownershipProvider.ownership(of: path) == .unowned else {
            throw DescriptorRelativeWorkerError.packageOwnedDestination
        }
    }

    private func ensureAbsent(_ name: String, directoryFD: Int32) throws {
        guard !exists(name, directoryFD: directoryFD) else { throw DescriptorRelativeWorkerError.destinationExists }
    }
    private func exists(_ name: String, directoryFD: Int32) -> Bool {
        var info = stat()
        return name.withCString { fstatat(directoryFD, $0, &info, AT_SYMLINK_NOFOLLOW) == 0 }
    }
    private func sameInode(name: String, directoryFD: Int32, expected: stat) -> Bool {
        var actual = stat()
        let result = name.withCString { fstatat(directoryFD, $0, &actual, AT_SYMLINK_NOFOLLOW) }
        return result == 0 && (actual.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) &&
            actual.st_dev == expected.st_dev && actual.st_ino == expected.st_ino
    }
    @discardableResult
    private func unlinkIfSameInode(name: String, directoryFD: Int32, expected: stat) -> Bool {
        guard sameInode(name: name, directoryFD: directoryFD, expected: expected) else { return false }
        return name.withCString { unlinkat(directoryFD, $0, 0) == 0 }
    }
}
