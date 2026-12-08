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
    case cannotOpenPath
    case stagedFileNotRegular
    case destinationExists
    case publishFailed
    case pairMismatch
    case rollbackRefused
    case unsupportedOperation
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
        self.configuredDeploymentRoot = Self.realPath(deploymentRoot.path)
        self.ownershipProvider = ownershipProvider
        self.requestAuthorizer = requestAuthorizer
    }

    public func perform(_ request: PluginPairWorkerRequest) async throws -> String {
        try validator.validate(request)
        guard await requestAuthorizer.authorize(request) else { throw DescriptorRelativeWorkerError.unauthorized }
        // Resolve static layout symlinks (e.g. Darwin /var -> /private/var) before the
        // descriptor-relative walk. The internal openat(O_NOFOLLOW) chain still rejects any
        // component that has been replaced by a symlink between this check and its use.
        let realRoot = Self.realPath(request.deploymentRoot)
        let realDestination = Self.realPath(request.destinationDirectory)
        let realStagedDylib = Self.realPath(request.stagedDylibPath)
        let realStagedPlist = Self.realPath(request.stagedPlistPath)
        guard realRoot == configuredDeploymentRoot else {
            throw DescriptorRelativeWorkerError.invalidRequest
        }

        let rootFD = try openDirectoryTree(configuredDeploymentRoot)
        defer { _ = close(rootFD) }
        let destinationFD = try openDirectoryBeneath(rootFD: rootFD, rootPath: configuredDeploymentRoot,
                                                     directoryPath: realDestination)
        defer { _ = close(destinationFD) }
        let dylib = try openRegularFile(realStagedDylib)
        defer { _ = close(dylib.fd); _ = close(dylib.parentFD) }
        let plist = try openRegularFile(realStagedPlist)
        defer { _ = close(plist.fd); _ = close(plist.parentFD) }
        let dylibDestination = realDestination + "/" + request.dylibFilename
        let plistDestination = realDestination + "/" + request.plistFilename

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

    private static func printDiagnostic(_ message: String) {
        print(message)
        message.withCString { fputs($0, stderr) }
        "\n".withCString { fputs($0, stderr) }
    }

    private static func logOpenFailure(component: String, errno: Int32) {
        let detail = "errno=\(errno) \(String(cString: strerror(errno))) component=\(component)"
        printDiagnostic("[FilterKitWorker] cannotOpenPath \(detail)")
    }

    private static func realPath(_ absolutePath: String) -> String {
        // Use POSIX realpath() rather than Foundation resolvingSymlinksInPath: the latter
        // falls back to a text-only lstat walk once any component cannot be resolved, which
        // can leave a Darwin layout link such as /var -> /private/var in the resulting path.
        // realpath() walks every existing component with readlink and returns the canonical
        // absolute path. A missing/absent path falls back to standardized form.
        let resolved: String? = absolutePath.withCString { cPath in
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            guard let result = realpath(cPath, &buffer) else { return nil }
            return String(cString: result)
        }
        guard let resolved = resolved else {
            return URL(fileURLWithPath: absolutePath).standardizedFileURL.path
        }
        return URL(fileURLWithPath: resolved).standardizedFileURL.path
    }

    private func openDirectoryTree(_ absolutePath: String) throws -> Int32 {
        guard absolutePath.hasPrefix("/"), !absolutePath.contains("..") else { throw DescriptorRelativeWorkerError.invalidRequest }
        printDiagnostic("[FilterKitWorker] openDirectoryTree path=\(absolutePath)")
        let fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else {
            logOpenFailure(component: "/", errno: errno)
            throw DescriptorRelativeWorkerError.cannotOpenPath
        }
        return try descend(fd: fd, components: absolutePath.split(separator: "/").map(String.init))
    }

    private func openDirectoryBeneath(rootFD: Int32, rootPath: String, directoryPath: String) throws -> Int32 {
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        let relative = directoryPath == rootPath ? "" : String(directoryPath.dropFirst(prefix.count))
        guard directoryPath == rootPath || directoryPath.hasPrefix(prefix) else { throw DescriptorRelativeWorkerError.invalidRequest }
        let duplicate = dup(rootFD)
        guard duplicate >= 0 else {
            logOpenFailure(component: "(dup rootFD)", errno: errno)
            throw DescriptorRelativeWorkerError.cannotOpenPath
        }
        return try descend(fd: duplicate, components: relative.isEmpty ? [] : relative.split(separator: "/").map(String.init))
    }

    private func descend(fd initialFD: Int32, components: [String]) throws -> Int32 {
        var current = initialFD
        for component in components {
            let next = component.withCString { openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
            guard next >= 0 else {
                logOpenFailure(component: component, errno: errno)
                _ = close(current); throw DescriptorRelativeWorkerError.cannotOpenPath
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
        let parentFD = try openDirectoryTree(parentPath)
        let fd = basename.withCString { openat(parentFD, $0, O_RDONLY | O_NOFOLLOW) }
        guard fd >= 0 else {
            logOpenFailure(component: basename, errno: errno)
            _ = close(parentFD); throw DescriptorRelativeWorkerError.cannotOpenPath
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
