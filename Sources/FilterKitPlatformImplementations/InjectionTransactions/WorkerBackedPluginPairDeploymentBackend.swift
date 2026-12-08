import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum WorkerBackedDeploymentError: Error, Sendable, Equatable {
    case invalidConfiguration
    case invalidSourceFile
    case stagingFailed
    case invalidTargetBundleIdentifier
    case workerIdentity(AuthenticatedWorkerError)
}

/// Bridges the existing JournaledPluginDeployment to the constrained pair worker.
/// The supplied client must be a real authenticated IPC transport; this backend deliberately
/// does not accept a raw in-process ConstrainedPluginPairWorker.
public actor WorkerBackedPluginPairDeploymentBackend: PluginPairDeploymentBackend {
    private let worker: any AuthenticatedPluginPairWorkerClient
    private let stagingDirectory: URL
    private let deploymentRoot: URL
    private let destinationDirectory: URL
    private let environment: String
    private let expectedSigningIdentifier: String
    private let expectedTeamIdentifier: String?
    private let protocolVersion: Int

    public init(worker: any AuthenticatedPluginPairWorkerClient,
                stagingDirectory: URL,
                deploymentRoot: URL,
                destinationDirectory: URL,
                environment: String,
                expectedSigningIdentifier: String,
                expectedTeamIdentifier: String?,
                protocolVersion: Int = PluginPairWorkerWireProtocol.currentVersion) throws {
        let root = deploymentRoot.standardizedFileURL
        let destination = destinationDirectory.standardizedFileURL
        let rootPath = root.path
        let destinationPath = destination.path
        guard (environment == "rootless" || environment == "roothide"),
              rootPath.hasPrefix("/"), destinationPath == rootPath || destinationPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/"),
              !expectedSigningIdentifier.isEmpty,
              stagingDirectory.isFileURL,
              stagingDirectory.standardizedFileURL.path.hasPrefix("/") else {
            throw WorkerBackedDeploymentError.invalidConfiguration
        }
        self.worker = worker
        self.stagingDirectory = stagingDirectory.standardizedFileURL
        self.deploymentRoot = root
        self.destinationDirectory = destination
        self.environment = environment
        self.expectedSigningIdentifier = expectedSigningIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.protocolVersion = protocolVersion
    }

    public func makeRecord(dylib: URL, filterData: Data,
                           targetBundleIdentifier: String) async throws -> DeploymentTransactionRecord {
        guard Self.validBundleIdentifier(targetBundleIdentifier),
              Self.regularFile(dylib.path) else { throw WorkerBackedDeploymentError.invalidSourceFile }
        let filename = dylib.lastPathComponent
        guard filename.hasSuffix(".dylib"), filename == URL(fileURLWithPath: filename).lastPathComponent,
              !filename.contains("..") else { throw WorkerBackedDeploymentError.invalidSourceFile }
        let plistName = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent + ".plist"
        let base = destinationDirectory.appendingPathComponent(filename).path
        let plist = destinationDirectory.appendingPathComponent(plistName).path
        return DeploymentTransactionRecord(pluginIdentifier: URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent,
                                           targetBundleIdentifier: targetBundleIdentifier,
                                           sourceDylibPath: dylib.standardizedFileURL.path,
                                           destinationDylibPath: base,
                                           destinationPlistPath: plist)
    }

    public func prepare(record: DeploymentTransactionRecord, filterData: Data) async throws {
        try await validatePeer()
        let staged = try stage(record: record, filterData: filterData)
        try await send(.preparePair, record: record, staged: staged)
    }

    public func commit(record: DeploymentTransactionRecord) async throws {
        try await validatePeer()
        let staged = try existingStage(record: record)
        try await send(.publishPair, record: record, staged: staged)
    }

    public func verify(record: DeploymentTransactionRecord) async throws {
        try await validatePeer()
        let staged = try existingStage(record: record)
        try await send(.verifyPair, record: record, staged: staged)
    }

    public func rollback(record: DeploymentTransactionRecord) async throws {
        try await validatePeer()
        let staged = try existingStage(record: record)
        try await send(.rollbackPair, record: record, staged: staged)
    }

    public func finalize(record: DeploymentTransactionRecord) async {
        // Called only after the terminal state is durable. Never follow symlinks while cleaning.
        let paths = stagePaths(for: record)
        for path in [paths.dylib, paths.plist] {
            guard Self.regularFile(path.path) else { continue }
            _ = path.path.withCString { unlink($0) }
        }
        Self.syncDirectory(stagingDirectory)
    }

    private func validatePeer() async throws {
        let identity = try await worker.handshake()
        guard identity.protocolVersion == protocolVersion else {
            throw WorkerBackedDeploymentError.workerIdentity(.protocolMismatch)
        }
        guard identity.transportPeerVerified else {
            throw WorkerBackedDeploymentError.workerIdentity(.untrustedPeer)
        }
        guard identity.signingIdentifier == expectedSigningIdentifier,
              identity.signingTeamIdentifier == expectedTeamIdentifier else {
            throw WorkerBackedDeploymentError.workerIdentity(.wrongSigningIdentity)
        }
        guard identity.effectiveUID == 0 else {
            throw WorkerBackedDeploymentError.workerIdentity(.insufficientPrivilege)
        }
    }

    private func stage(record: DeploymentTransactionRecord, filterData: Data) throws -> (dylib: URL, plist: URL) {
        try ensureStagingDirectory()
        let paths = stagePaths(for: record)
        if !Self.regularFile(paths.dylib.path) {
            guard !Self.pathExists(paths.dylib.path) else { throw WorkerBackedDeploymentError.stagingFailed }
            do { try FileManager.default.copyItem(at: URL(fileURLWithPath: record.sourceDylibPath), to: paths.dylib) }
            catch { throw WorkerBackedDeploymentError.stagingFailed }
        }
        if !Self.regularFile(paths.plist.path) {
            guard !Self.pathExists(paths.plist.path) else { throw WorkerBackedDeploymentError.stagingFailed }
            do { try filterData.write(to: paths.plist, options: .atomic) }
            catch { throw WorkerBackedDeploymentError.stagingFailed }
        }
        guard Self.regularFile(paths.dylib.path), Self.regularFile(paths.plist.path) else {
            throw WorkerBackedDeploymentError.stagingFailed
        }
        return paths
    }

    private func existingStage(record: DeploymentTransactionRecord) throws -> (dylib: URL, plist: URL) {
        let paths = stagePaths(for: record)
        guard Self.regularFile(paths.dylib.path), Self.regularFile(paths.plist.path) else {
            throw WorkerBackedDeploymentError.stagingFailed
        }
        return paths
    }

    private func ensureStagingDirectory() throws {
        do { try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true) }
        catch { throw WorkerBackedDeploymentError.stagingFailed }
        guard Self.directoryWithoutFollowingSymlink(stagingDirectory.path) else {
            throw WorkerBackedDeploymentError.stagingFailed
        }
    }

    private func stagePaths(for record: DeploymentTransactionRecord) -> (dylib: URL, plist: URL) {
        let stem = record.id.uuidString.lowercased()
        return (stagingDirectory.appendingPathComponent(stem + ".dylib"),
                stagingDirectory.appendingPathComponent(stem + ".plist"))
    }

    private func send(_ operation: PluginPairWorkerOperation, record: DeploymentTransactionRecord,
                      staged: (dylib: URL, plist: URL)) async throws {
        let request = PluginPairWorkerRequest(transactionID: record.id, operation: operation,
                                              environment: environment,
                                              deploymentRoot: deploymentRoot.path,
                                              dylibFilename: URL(fileURLWithPath: record.destinationDylibPath).lastPathComponent,
                                              plistFilename: URL(fileURLWithPath: record.destinationPlistPath).lastPathComponent,
                                              stagedDylibPath: staged.dylib.path,
                                              stagedPlistPath: staged.plist.path,
                                              destinationDirectory: destinationDirectory.path)
        _ = try await worker.perform(request)
    }

    private static func validBundleIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
    }

    private static func regularFile(_ path: String) -> Bool {
        var info = stat()
        return path.withCString { lstat($0, &info) } == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }

    private static func directoryWithoutFollowingSymlink(_ path: String) -> Bool {
        var info = stat()
        return path.withCString { lstat($0, &info) } == 0 && (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
    }

    private static func pathExists(_ path: String) -> Bool {
        var info = stat()
        return path.withCString { lstat($0, &info) } == 0
    }

    private static func syncDirectory(_ url: URL) {
        let fd = url.path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if fd >= 0 { _ = fsync(fd); _ = close(fd) }
    }
}
