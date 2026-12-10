import Foundation

public struct FileDeployer {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    public func deploy(dylib: URL, plistData: Data, into directory: InjectionDirectory) throws -> [String] {
        let dylibName = dylib.lastPathComponent
        let pluginName = URL(fileURLWithPath: dylibName).deletingPathExtension().lastPathComponent
        let destinationDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(dylibName)
        let destinationPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(pluginName + ".plist")
        // Verify the actual spawned identity. The subsequent privileged stream
        // creation itself is the definitive target-directory write check, so do
        // not spawn separate `test -d` / `test -w` preflight processes.
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let testCandidates = commands.candidates(named: "test")
        guard !testCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test 命令")
        }

        // Check collisions before reading/streaming a potentially large dylib.
        var existing: [String] = []
        for destination in [destinationDylib.path, destinationPlist.path] {
            let status = try executor.runFirstAvailable(testCandidates, arguments: ["-e", destination])
            if status == 0 { existing.append(destination) }
            else if status != 1 { throw PluginInstallError.commandFailed("无法检查目标文件：\(destination)") }
        }
        if let existingPath = existing.first {
            throw PluginInstallError.destinationAlreadyExists(existingPath)
        }

        let catCandidates = commands.candidates(named: "cat")
        let wcCandidates = commands.candidates(named: "wc")
        guard !catCandidates.isEmpty, !wcCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 cat/wc，无法完成直接数据流部署与验证")
        }

        // The privileged receiver creates the temporary files inside ElleKit itself.
        // The app reads the security-scoped provider URL once and streams bytes over
        // a local socket; no FileManager.copyItem or app-container dylib copy occurs.
        let token = UUID().uuidString
        let stagingDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(dylibName).filterkit-\(token).tmp")
        let stagingPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(pluginName).plist.filterkit-\(token).tmp")
        defer { try? command("rm", ["-f", stagingDylib.path, stagingPlist.path]) }

        let dylibBytes = try executor.streamFile(from: dylib, to: stagingDylib.path, using: catCandidates)
        let plistBytes = try executor.streamData(plistData, to: stagingPlist.path, using: catCandidates)
        guard dylibBytes > 0, plistBytes > 0 else {
            throw PluginInstallError.fileVerificationFailed("插件数据为空：\(dylibName)")
        }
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
            try verifyFileSize(wcCandidates, path: destinationDylib.path, expected: dylibBytes)
            try verifyFileSize(wcCandidates, path: destinationPlist.path, expected: plistBytes)
            try verifyPublishedFile(destinationDylib.path, executable: true)
            try verifyPublishedFile(destinationPlist.path, executable: false)
        } catch {
            var cleanupErrors: [String] = []
            if publishedDylib { do { try command("rm", ["-f", destinationDylib.path]) } catch { cleanupErrors.append(error.localizedDescription) } }
            if publishedPlist { do { try command("rm", ["-f", destinationPlist.path]) } catch { cleanupErrors.append(error.localizedDescription) } }
            if cleanupErrors.isEmpty { throw error }
            throw PluginInstallError.commandFailed("插件部署失败：\(error.localizedDescription)；清理新文件时发生错误：\(cleanupErrors.joined(separator: "；"))")
        }
        return [destinationDylib.path, destinationPlist.path]
    }

    /// Replaces an existing ElleKit plist through the same verified persona-99
    /// execution path used by Native deployment. The app process never writes to
    /// the protected injection directory directly.
    public func replacePlist(data: Data, at destination: URL, inDirectory directoryPath: String) throws {
        let root = URL(fileURLWithPath: directoryPath).standardizedFileURL.path
        #if !canImport(Darwin)
        // Host-side unit-test implementation only. iOS production always uses the
        // persona-99 branch below; Linux has no Darwin persona API.
        try data.write(to: destination, options: .atomic)
        return
        #else
        let target = destination.standardizedFileURL
        guard target.deletingLastPathComponent().path == root,
              target.pathExtension.lowercased() == "plist" else {
            throw PluginInstallError.commandFailed("扩展关联目标不在当前 ElleKit 插件目录")
        }

        let manager = FileManager.default
        let token = UUID().uuidString
        let local = manager.temporaryDirectory.appendingPathComponent("FilterKit-Association-\(token).plist")
        let remote = URL(fileURLWithPath: root).appendingPathComponent(".\(target.lastPathComponent).filterkit-\(token).tmp")
        defer {
            try? manager.removeItem(at: local)
            try? command("rm", ["-f", remote.path])
        }
        try data.write(to: local, options: .atomic)
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let test = commands.candidates(named: "test")
        guard try executor.runFirstAvailable(test, arguments: ["-d", root]) == 0,
              try executor.runFirstAvailable(test, arguments: ["-w", root]) == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable("persona 99 无法写入 ElleKit 插件目录")
        }
        try command("cp", ["-f", local.path, remote.path])
        try command("chown", ["0:0", remote.path])
        try command("chmod", ["0644", remote.path])
        let cmp = commands.candidates(named: "cmp")
        try verifyIdentical(cmp, source: local.path, destination: remote.path)
        try command("mv", ["-f", remote.path, target.path])
        try verifyIdentical(cmp, source: local.path, destination: target.path)
        try verifyPublishedFile(target.path, executable: false)
        #endif
    }

    public func remove(installedPaths: [String], from directory: InjectionDirectory) throws {
        let root = URL(fileURLWithPath: directory.path).standardizedFileURL.path
        let paths = Array(Set(installedPaths)).sorted()
        guard !paths.isEmpty else { throw PluginInstallError.commandFailed("没有可删除文件") }
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.deletingLastPathComponent().path == root,
                  url.pathExtension == "dylib" || url.pathExtension == "plist" else {
                throw PluginInstallError.commandFailed("待删除路径超出当前插件目录，拒绝删除：\(path)")
            }
        }
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let candidates = commands.candidates(named: "rm")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 rm") }
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: ["-f"] + paths)
        guard result.0 == 0 else {
            throw PluginInstallError.commandFailed("插件文件删除失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func verifyFileSize(_ candidates: [String], path: String, expected: UInt64) throws {
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: ["-c", path])
        guard result.0 == 0,
              let token = result.1.split(whereSeparator: { $0.isWhitespace }).first,
              let actual = UInt64(token), actual == expected else {
            throw PluginInstallError.fileVerificationFailed("部署文件长度验证失败：\(path)（期望 \(expected) bytes，实际输出：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))）")
        }
    }

    private func verifyIdentical(_ candidates: [String], source: String, destination: String) throws {
        let status = try executor.runFirstAvailable(candidates, arguments: ["-s", source, destination])
        guard status == 0 else { throw PluginInstallError.fileVerificationFailed(destination) }
    }

    private func verifyPublishedFile(_ path: String, executable: Bool) throws {
        let testCandidates = commands.candidates(named: "test")
        guard !testCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test，无法验证部署结果")
        }
        for flag in ["-f"] + (executable ? ["-x"] : []) {
            let status = try executor.runFirstAvailable(testCandidates, arguments: [flag, path])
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
