import Foundation

public struct DeployedFileOwnership: Sendable, Equatable {
    public let uid: Int
    public let gid: Int

    public static func parse(_ output: String) -> DeployedFileOwnership? {
        let fields = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, let uid = Int(fields[0]), let gid = Int(fields[1]) else { return nil }
        return DeployedFileOwnership(uid: uid, gid: gid)
    }
}

public struct FileDeployer {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    public func deploy(dylib: URL, plistData: Data, into directory: InjectionDirectory, allowReplacingExisting: Bool = false) throws -> [String] {
        let dylibName = dylib.lastPathComponent
        let pluginName = URL(fileURLWithPath: dylibName).deletingPathExtension().lastPathComponent
        let destinationDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(dylibName)
        let destinationPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(pluginName + ".plist")
        let manager = FileManager.default

        // Verify the actual spawned identity and directory access before touching
        // the live ElleKit location. This is an execution prerequisite, not an
        // additional jailbreak/eligibility policy.
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let testCandidates = commands.candidates(named: "test")
        guard !testCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test 命令")
        }
        let directoryStatus = try executor.runFirstAvailable(testCandidates, arguments: ["-d", directory.path])
        guard directoryStatus == 0 else {
            throw PluginInstallError.commandFailed("persona 99 无法访问 ElleKit 目录：\(directory.path)")
        }
        let writableStatus = try executor.runFirstAvailable(testCandidates, arguments: ["-w", directory.path])
        guard writableStatus == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable("persona 99 对 ElleKit 目录没有写入权限：\(directory.path)")
        }

        let cmpCandidates = commands.candidates(named: "cmp")
        // Do not run artificial command self-tests before every injection. Keep only
        // the utilities required by the actual destination check and post-copy compare.
        guard !cmpCandidates.isEmpty, !testCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少部署所需的 cmp/test 命令")
        }

        // Existing files may only be replaced when the application layer has
        // verified an exact, complete FilterKit Native receipt and DPKG ownership
        // checks. A basename collision alone never grants replacement authority.
        let token = UUID().uuidString
        let stagingDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(dylibName).filterkit-\(token).tmp")
        let stagingPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(pluginName).plist.filterkit-\(token).tmp")
        let backupDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(dylibName).filterkit-\(token).bak")
        let backupPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(pluginName).plist.filterkit-\(token).bak")
        let localDylib = manager.temporaryDirectory.appendingPathComponent("\(token)-\(dylibName)")
        let localPlist = manager.temporaryDirectory.appendingPathComponent("\(token).plist")
        var preserveBackupsForManualRecovery = false
        defer {
            try? manager.removeItem(at: localDylib)
            try? manager.removeItem(at: localPlist)
            let temporaryPaths = [stagingDylib.path, stagingPlist.path]
                + (preserveBackupsForManualRecovery ? [] : [backupDylib.path, backupPlist.path])
            try? command("rm", ["-f"] + temporaryPaths)
        }

        // Read security-scoped picker files in the app process; the privileged child
        // consumes only files in the app's own temporary container.
        try manager.copyItem(at: dylib, to: localDylib)
        try plistData.write(to: localPlist, options: .atomic)
        try command("cp", ["-f", localDylib.path, stagingDylib.path])
        try command("cp", ["-f", localPlist.path, stagingPlist.path])
        try command("chown", ["0:0", stagingDylib.path, stagingPlist.path])
        try command("chmod", ["0755", stagingDylib.path])
        try command("chmod", ["0644", stagingPlist.path])

        var existing: [String] = []
        for destination in [destinationDylib.path, destinationPlist.path] {
            let status = try executor.runFirstAvailable(testCandidates, arguments: ["-e", destination])
            if status == 0 { existing.append(destination) }
            else if status != 1 { throw PluginInstallError.commandFailed("无法检查目标文件：\(destination)") }
        }
        if !existing.isEmpty && !allowReplacingExisting {
            throw PluginInstallError.destinationAlreadyExists(existing[0])
        }

        // Keep the previous pair until the new pair has been published and verified.
        // If either publish or verification fails, remove the new pair and restore
        // every previous file that was moved aside.
        var backedUpDylib = false
        var backedUpPlist = false
        var publishedDylib = false
        var publishedPlist = false
        do {
            if existing.contains(destinationDylib.path) {
                try command("mv", [destinationDylib.path, backupDylib.path])
                backedUpDylib = true
            }
            if existing.contains(destinationPlist.path) {
                try command("mv", [destinationPlist.path, backupPlist.path])
                backedUpPlist = true
            }
            try command("mv", [stagingDylib.path, destinationDylib.path])
            publishedDylib = true
            try command("mv", [stagingPlist.path, destinationPlist.path])
            publishedPlist = true
            try verifyIdentical(cmpCandidates, source: localDylib.path, destination: destinationDylib.path)
            try verifyIdentical(cmpCandidates, source: localPlist.path, destination: destinationPlist.path)
            try verifyPublishedFile(destinationDylib.path, executable: true)
            try verifyPublishedFile(destinationPlist.path, executable: false)
        } catch {
            var rollbackErrors: [String] = []
            if publishedDylib { do { try command("rm", ["-f", destinationDylib.path]) } catch { rollbackErrors.append(error.localizedDescription) } }
            if publishedPlist { do { try command("rm", ["-f", destinationPlist.path]) } catch { rollbackErrors.append(error.localizedDescription) } }
            if backedUpDylib { do { try command("mv", [backupDylib.path, destinationDylib.path]) } catch { rollbackErrors.append(error.localizedDescription) } }
            if backedUpPlist { do { try command("mv", [backupPlist.path, destinationPlist.path]) } catch { rollbackErrors.append(error.localizedDescription) } }
            if rollbackErrors.isEmpty { throw error }
            preserveBackupsForManualRecovery = true
            throw PluginInstallError.commandFailed("插件替换失败：\(error.localizedDescription)；恢复旧文件也失败：\(rollbackErrors.joined(separator: "；"))。旧文件备份已保留在 ElleKit 目录的 .filterkit-*.bak 文件中，请勿删除。")
        }
        // Verification succeeded; backups are no longer needed.
        try command("rm", ["-f", backupDylib.path, backupPlist.path])
        return [destinationDylib.path, destinationPlist.path]
    }

    public func remove(installedPaths: [String], from directory: InjectionDirectory) throws {
        let root = URL(fileURLWithPath: directory.path).standardizedFileURL.path
        let paths = Array(Set(installedPaths)).sorted()
        guard !paths.isEmpty else { throw PluginInstallError.commandFailed("安装记录没有可卸载文件") }
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().path == root,
                  url.pathExtension == "dylib" || url.pathExtension == "plist" else {
                throw PluginInstallError.commandFailed("安装记录路径超出当前插件目录，拒绝删除：\(path)")
            }
        }
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let candidates = commands.candidates(named: "rm")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 rm") }
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: ["-f"] + paths)
        guard result.0 == 0 else {
            throw PluginInstallError.commandFailed("Native 插件文件删除失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func verifyIdentical(_ candidates: [String], source: String, destination: String) throws {
        let status = try executor.runFirstAvailable(candidates, arguments: ["-s", source, destination])
        guard status == 0 else { throw PluginInstallError.fileVerificationFailed(destination) }
    }

    private func verifyPublishedFile(_ path: String, executable: Bool) throws {
        let testCandidates = commands.candidates(named: "test")
        let statCandidates = commands.candidates(named: "stat")
        guard !testCandidates.isEmpty, !statCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test/stat，无法验证部署结果")
        }
        for flag in ["-f", "-r"] + (executable ? ["-x"] : []) {
            let status = try executor.runFirstAvailable(testCandidates, arguments: [flag, path])
            guard status == 0 else {
                throw PluginInstallError.fileVerificationFailed("文件检查失败（test \(flag)）：\(path)")
            }
        }
        // Bootstrap stat implementations differ: GNU/coreutils and BusyBox use
        // `-c`, while Darwin/BSD stat uses `-f`. Try the GNU form first (the
        // Dopamine bootstrap commonly exposes this implementation), then the
        // BSD form. Do not interpret a successful filesystem report as file
        // ownership; only accept a strict numeric uid:gid pair.
        let statArgumentSets = [
            ["-c", "%u:%g", path],
            ["-f", "%u:%g", path]
        ]
        var parsedOwnership: DeployedFileOwnership?
        var ownershipDiagnostics: [String] = []
        for arguments in statArgumentSets {
            let result = try executor.runCaptureFirstAvailable(statCandidates, arguments: arguments)
            let output = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.0 == 0, let parsed = DeployedFileOwnership.parse(output) {
                parsedOwnership = parsed
                break
            }
            if !output.isEmpty {
                ownershipDiagnostics.append(output)
            }
        }
        guard let owner = parsedOwnership else {
            let diagnostic = ownershipDiagnostics.last ?? "stat 未返回可解析的 uid:gid"
            throw PluginInstallError.fileVerificationFailed("无法读取文件所有者（已尝试 GNU/BSD stat 格式）：\(diagnostic)：\(path)")
        }
        guard owner.uid == 0, owner.gid == 0 else {
            throw PluginInstallError.fileVerificationFailed("文件所有者不是 root:wheel（实际 uid:gid = \(owner.uid):\(owner.gid)）：\(path)")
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
