import Foundation

/// Publishes configuration bytes into jailbreak-protected directories.
/// The sandboxed process writes only its own temporary source file; persona 99
/// creates the destination-side sibling, sets metadata, and atomically renames it.
public struct RootFileWriter {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    public func replace(_ data: Data, at destination: URL) throws {
        let manager = FileManager.default
        let target = destination.standardizedFileURL
        let temporaryRoot = manager.temporaryDirectory.standardizedFileURL.path
        let temporaryPrefix = temporaryRoot.hasSuffix("/") ? temporaryRoot : temporaryRoot + "/"

        // Unit tests and app-private state may use ordinary Foundation writes.
        // Jailbreak paths must never fall through to FileManager.write.
        if target.path == temporaryRoot || target.path.hasPrefix(temporaryPrefix) {
            try data.write(to: target, options: .atomic)
            return
        }

        let parent = target.deletingLastPathComponent()
        guard parent.path != target.path, !target.lastPathComponent.isEmpty else {
            throw PluginInstallError.commandFailed("插件关联配置目标路径无效：\(target.path)")
        }

        let token = UUID().uuidString
        let local = manager.temporaryDirectory.appendingPathComponent("FilterKit-Association-\(token).plist")
        let staged = parent.appendingPathComponent(".\(target.lastPathComponent).filterkit-\(token).tmp")
        var stagingMayExist = false
        defer {
            try? manager.removeItem(at: local)
            if stagingMayExist { try? run("rm", ["-f", staged.path]) }
        }

        do {
            try data.write(to: local, options: .atomic)
            guard manager.fileExists(atPath: local.path),
                  (try? manager.attributesOfItem(atPath: local.path)[.size] as? NSNumber)?.intValue == data.count else {
                throw PluginInstallError.fileVerificationFailed("关联配置本地暂存文件不完整")
            }

            _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))

            let test = commands.candidates(named: "test")
            guard !test.isEmpty else { throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 test 命令") }
            let parentExists = try executor.runFirstAvailable(test, arguments: ["-d", parent.path])
            guard parentExists == 0 else {
                throw PluginInstallError.commandFailed("persona 99 无法访问 Tweakinject 目录：\(parent.path)")
            }
            let parentWritable = try executor.runFirstAvailable(test, arguments: ["-w", parent.path])
            guard parentWritable == 0 else {
                throw PluginInstallError.privilegeExecutionUnavailable("persona 99 对插件目录没有写入权限：\(parent.path)")
            }

            // All destination-side operations are performed after persona 99 has
            // started. No posix_spawn file action attempts to open a protected path.
            stagingMayExist = true
            try run("cp", ["-f", local.path, staged.path])
            try run("chown", ["0:0", staged.path])
            try run("chmod", ["0644", staged.path])
            try verifyIdentical(local.path, staged.path)
            try run("mv", ["-f", staged.path, target.path])
            stagingMayExist = false
            try verifyIdentical(local.path, target.path)

            for flag in ["-f", "-r"] {
                let status = try executor.runFirstAvailable(test, arguments: [flag, target.path])
                guard status == 0 else {
                    throw PluginInstallError.fileVerificationFailed("关联配置发布后检查失败（test \(flag)）：\(target.path)")
                }
            }
        } catch {
            throw PluginInstallError.commandFailed("persona 99 发布插件关联配置失败（目标：\(target.path)）：\(error.localizedDescription)")
        }
    }

    private func verifyIdentical(_ source: String, _ destination: String) throws {
        let candidates = commands.candidates(named: "cmp")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 cmp 命令") }
        let status = try executor.runFirstAvailable(candidates, arguments: ["-s", source, destination])
        guard status == 0 else { throw PluginInstallError.fileVerificationFailed(destination) }
    }

    private func run(_ name: String, _ arguments: [String]) throws {
        let candidates = commands.candidates(named: name)
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 \(name) 命令") }
        let result = try executor.runCaptureFirstAvailable(candidates, arguments: arguments)
        guard result.0 == 0 else {
            let detail = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PluginInstallError.commandFailed("\(name) 执行失败（exit \(result.0)）\(detail.isEmpty ? "" : "：\(detail)")")
        }
    }
}
