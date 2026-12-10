import Foundation

/// A short-lived, task-scoped authorization snapshot. It avoids repeating persona
/// identity and destination-directory preflight for every component in one batch.
/// It is never persisted or reused across installation tasks.
public struct PreparedNativeDeployment: Sendable, Equatable {
    public let directory: InjectionDirectory
    fileprivate let testCandidates: [String]
    fileprivate let cmpCandidates: [String]
    fileprivate let rmCandidates: [String]
}

public struct NativeDeploymentReceipt: Sendable, Equatable {
    public let installedPaths: [String]
    public let wasAlreadyPresent: Bool
}

public struct FileDeployer {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    /// Performs the expensive, invariant checks once for a batch. Individual file
    /// operations still run as persona 99 and retain their own publication checks.
    public func prepare(into directory: InjectionDirectory) throws -> PreparedNativeDeployment {
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let testCandidates = commands.candidates(named: "test")
        let cmpCandidates = commands.candidates(named: "cmp")
        let rmCandidates = commands.candidates(named: "rm")
        guard !testCandidates.isEmpty, !cmpCandidates.isEmpty, !rmCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少部署所需的 cmp/test/rm 命令")
        }
        let directoryStatus = try executor.runFirstAvailable(testCandidates, arguments: ["-d", directory.path])
        guard directoryStatus == 0 else {
            throw PluginInstallError.commandFailed("persona 99 无法访问 ElleKit 目录：\(directory.path)")
        }
        let writableStatus = try executor.runFirstAvailable(testCandidates, arguments: ["-w", directory.path])
        guard writableStatus == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable("persona 99 对 ElleKit 目录没有写入权限：\(directory.path)")
        }
        return PreparedNativeDeployment(directory: directory,
                                        testCandidates: testCandidates,
                                        cmpCandidates: cmpCandidates,
                                        rmCandidates: rmCandidates)
    }

    /// Compatibility entry point for callers outside a batch.
    public func deploy(dylib: URL, plistData: Data, into directory: InjectionDirectory) throws -> [String] {
        try deploy(dylib: dylib, plistData: plistData, using: prepare(into: directory)).installedPaths
    }

    /// Deploys one normalized Dylib + effective Filter plist pair using a prepared
    /// task context. Exact existing pairs are recognized across separate app runs;
    /// partial or conflicting destinations are never overwritten.
    public func deploy(dylib: URL, plistData: Data,
                       using prepared: PreparedNativeDeployment) throws -> NativeDeploymentReceipt {
        let directory = prepared.directory
        let dylibName = dylib.lastPathComponent
        let pluginName = URL(fileURLWithPath: dylibName).deletingPathExtension().lastPathComponent
        let destinationDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(dylibName)
        let destinationPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(pluginName + ".plist")
        let manager = FileManager.default
        let token = UUID().uuidString
        let stagingDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(dylibName).filterkit-\(token).tmp")
        let stagingPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(pluginName).plist.filterkit-\(token).tmp")
        let localDylib = isInsideTemporaryContainer(dylib, manager: manager)
            ? dylib
            : manager.temporaryDirectory.appendingPathComponent("\(token)-\(dylibName)")
        let ownsLocalDylib = localDylib != dylib
        let localPlist = manager.temporaryDirectory.appendingPathComponent("\(token).plist")
        var stagingMayExist = false
        defer {
            if ownsLocalDylib { try? manager.removeItem(at: localDylib) }
            try? manager.removeItem(at: localPlist)
            if stagingMayExist { try? command("rm", ["-f", stagingDylib.path, stagingPlist.path]) }
        }

        if ownsLocalDylib { try manager.copyItem(at: dylib, to: localDylib) }
        try plistData.write(to: localPlist, options: .atomic)

        let dylibExists = try destinationExists(destinationDylib.path, prepared: prepared)
        let plistExists = try destinationExists(destinationPlist.path, prepared: prepared)
        if dylibExists || plistExists {
            if dylibExists && plistExists {
                let sameDylib = try isIdentical(prepared.cmpCandidates,
                                                source: localDylib.path,
                                                destination: destinationDylib.path)
                if sameDylib {
                    let samePlist = try isIdentical(prepared.cmpCandidates,
                                                    source: localPlist.path,
                                                    destination: destinationPlist.path)
                    if samePlist {
                        return NativeDeploymentReceipt(installedPaths: [destinationDylib.path, destinationPlist.path],
                                                       wasAlreadyPresent: true)
                    }
                    throw PluginInstallError.destinationAlreadyExists(
                        "\(destinationDylib.path)（Dylib 已存在，但 Plist 配置不同；请使用扩展关联功能修改目标应用关联，避免重复部署）")
                }
            }
            let conflict = dylibExists ? destinationDylib.path : destinationPlist.path
            throw PluginInstallError.destinationAlreadyExists(conflict)
        }

        stagingMayExist = true
        try command("cp", ["-f", localDylib.path, stagingDylib.path])
        try command("cp", ["-f", localPlist.path, stagingPlist.path])
        try command("chown", ["0:0", stagingDylib.path, stagingPlist.path])
        try command("chmod", ["0755", stagingDylib.path])
        try command("chmod", ["0644", stagingPlist.path])

        var publishedDylib = false
        var publishedPlist = false
        do {
            try command("mv", [stagingDylib.path, destinationDylib.path])
            publishedDylib = true
            try command("mv", [stagingPlist.path, destinationPlist.path])
            publishedPlist = true
            stagingMayExist = false
            try verifyIdentical(prepared.cmpCandidates, source: localDylib.path, destination: destinationDylib.path)
            try verifyIdentical(prepared.cmpCandidates, source: localPlist.path, destination: destinationPlist.path)
            try verifyPublishedFile(destinationDylib.path, executable: true, prepared: prepared)
            try verifyPublishedFile(destinationPlist.path, executable: false, prepared: prepared)
        } catch {
            var cleanupErrors: [String] = []
            if publishedDylib { do { try command("rm", ["-f", destinationDylib.path]) } catch { cleanupErrors.append(error.localizedDescription) } }
            if publishedPlist { do { try command("rm", ["-f", destinationPlist.path]) } catch { cleanupErrors.append(error.localizedDescription) } }
            if cleanupErrors.isEmpty { throw error }
            throw PluginInstallError.commandFailed("插件部署失败：\(error.localizedDescription)；清理新文件时发生错误：\(cleanupErrors.joined(separator: "；"))")
        }
        return NativeDeploymentReceipt(installedPaths: [destinationDylib.path, destinationPlist.path],
                                       wasAlreadyPresent: false)
    }

    /// Rollback path for a prepared batch. Reuses the already verified persona-99
    /// context and rm candidate list instead of repeating identity preflight.
    public func remove(installedPaths: [String], using prepared: PreparedNativeDeployment) throws {
        try validateRemovablePaths(installedPaths, in: prepared.directory)
        let result = try executor.runCaptureFirstAvailable(prepared.rmCandidates, arguments: ["-f"] + Array(Set(installedPaths)).sorted())
        guard result.0 == 0 else {
            throw PluginInstallError.commandFailed("批次回滚删除失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    public func remove(installedPaths: [String], from directory: InjectionDirectory) throws {
        let paths = Array(Set(installedPaths)).sorted()
        try validateRemovablePaths(paths, in: directory)
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let candidates = commands.candidates(named: "rm")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 rm") }
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: ["-f"] + paths)
        guard result.0 == 0 else {
            throw PluginInstallError.commandFailed("插件文件删除失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func validateRemovablePaths(_ paths: [String], in directory: InjectionDirectory) throws {
        let root = URL(fileURLWithPath: directory.path).standardizedFileURL.path
        guard !paths.isEmpty else { throw PluginInstallError.commandFailed("没有可删除文件") }
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().path == root,
                  url.pathExtension == "dylib" || url.pathExtension == "plist" else {
                throw PluginInstallError.commandFailed("待删除路径超出当前插件目录，拒绝删除：\(path)")
            }
        }
    }

    private func destinationExists(_ path: String, prepared: PreparedNativeDeployment) throws -> Bool {
        let status = try executor.runFirstAvailable(prepared.testCandidates, arguments: ["-e", path])
        if status == 0 { return true }
        if status == 1 { return false }
        throw PluginInstallError.commandFailed("无法检查目标文件：\(path)")
    }

    private func isIdentical(_ candidates: [String], source: String, destination: String) throws -> Bool {
        let status = try executor.runFirstAvailable(candidates, arguments: ["-s", source, destination])
        if status == 0 { return true }
        if status == 1 { return false }
        throw PluginInstallError.commandFailed("比较文件失败：\(destination)")
    }

    private func isInsideTemporaryContainer(_ url: URL, manager: FileManager) -> Bool {
        let root = manager.temporaryDirectory.standardizedFileURL.path
        let candidate = url.standardizedFileURL.path
        return candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private func verifyIdentical(_ candidates: [String], source: String, destination: String) throws {
        guard try isIdentical(candidates, source: source, destination: destination) else {
            throw PluginInstallError.fileVerificationFailed(destination)
        }
    }

    private func verifyPublishedFile(_ path: String, executable: Bool,
                                     prepared: PreparedNativeDeployment) throws {
        for flag in ["-f", "-r"] + (executable ? ["-x"] : []) {
            let status = try executor.runFirstAvailable(prepared.testCandidates, arguments: [flag, path])
            guard status == 0 else {
                throw PluginInstallError.fileVerificationFailed("文件检查失败（test \(flag)）：\(path)")
            }
        }
    }

    private func command(_ name: String, _ arguments: [String]) throws {
        let candidates = commands.candidates(named: name)
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: arguments)
        guard result.0 == 0 else {
            throw PluginInstallError.commandFailed("\(name) exit \(result.0)：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
