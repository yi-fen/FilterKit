import Foundation

public struct FileDeployer {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    /// Checks every final destination before a multi-plugin transaction starts.
    /// This is advisory only; deploy() repeats the check immediately before publish.
    public func preflight(dylibURLs: [URL], into directory: InjectionDirectory) throws {
        guard !dylibURLs.isEmpty else { throw PluginInstallError.unsupportedInput }
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let tests = commands.candidates(named: "test")
        guard !tests.isEmpty else { throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test 命令") }
        var destinations = Set<String>()
        for dylib in dylibURLs {
            let stem = dylib.deletingPathExtension().lastPathComponent
            let names = [dylib.lastPathComponent, stem + ".plist"]
            for name in names {
                let destination = URL(fileURLWithPath: directory.path)
                    .appendingPathComponent(name).standardizedFileURL.path
                guard destinations.insert(destination.lowercased()).inserted else {
                    throw PluginInstallError.destinationAlreadyExists("批次内目标文件名冲突：\\(destination)")
                }
                let status = try executor.runFirstAvailable(tests, arguments: ["-e", destination])
                if status == 0 { throw PluginInstallError.destinationAlreadyExists(destination) }
                if status != 1 { throw PluginInstallError.commandFailed("无法检查目标文件：\\(destination)") }
            }
        }
    }

    public func deploy(dylib: URL, plistData: Data, into directory: InjectionDirectory) throws -> [String] {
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
        let linkCandidates = commands.candidates(named: "ln")
        guard !cmpCandidates.isEmpty, !testCandidates.isEmpty, !linkCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少部署所需的 cmp/test/ln 命令")
        }

        // The direct-file route never overwrites an existing plugin. DPKG ownership
        // is identified separately from the package database before reaching here.
        let token = UUID().uuidString
        let stagingDylib = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(dylibName).filterkit-\(token).tmp")
        let stagingPlist = URL(fileURLWithPath: directory.path).appendingPathComponent(".\(pluginName).plist.filterkit-\(token).tmp")
        let localPlist = manager.temporaryDirectory.appendingPathComponent("\(token).plist")
        defer {
            try? manager.removeItem(at: localPlist)
            try? command("rm", ["-f", stagingDylib.path, stagingPlist.path])
        }

        // AuthorizedInputStager has already produced an app-container snapshot.
        // Copy it directly to the destination-side temporary file; avoid a second
        // full-size Dylib copy in the app temporary directory.
        try plistData.write(to: localPlist, options: .atomic)
        try command("cp", ["-f", dylib.standardizedFileURL.path, stagingDylib.path])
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
        if let existingPath = existing.first {
            throw PluginInstallError.destinationAlreadyExists(existingPath)
        }

        var publishedDylib = false
        var publishedPlist = false
        do {
            // link(2) creates the destination atomically only when absent.
            // Unlike mv, it cannot overwrite a file published by a concurrent install.
            try command("ln", [stagingDylib.path, destinationDylib.path])
            publishedDylib = true
            try command("rm", ["-f", stagingDylib.path])
            try command("ln", [stagingPlist.path, destinationPlist.path])
            publishedPlist = true
            try command("rm", ["-f", stagingPlist.path])
            try verifyIdentical(cmpCandidates, source: dylib.standardizedFileURL.path, destination: destinationDylib.path)
            try verifyIdentical(cmpCandidates, source: localPlist.path, destination: destinationPlist.path)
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

    private func verifyIdentical(_ candidates: [String], source: String, destination: String) throws {
        let status = try executor.runFirstAvailable(candidates, arguments: ["-s", source, destination])
        guard status == 0 else { throw PluginInstallError.fileVerificationFailed(destination) }
    }

    private func verifyPublishedFile(_ path: String, executable: Bool) throws {
        let testCandidates = commands.candidates(named: "test")
        guard !testCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test，无法验证部署结果")
        }
        for flag in ["-f", "-r"] + (executable ? ["-x"] : []) {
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
