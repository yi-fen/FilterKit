import Foundation
#if canImport(Darwin)
import Darwin

@_silgen_name("posix_spawnattr_set_persona_np")
private func fk_posix_spawnattr_set_persona_np(_ attr: UnsafeMutablePointer<posix_spawnattr_t?>, _ persona: uid_t, _ flags: UInt32) -> Int32
@_silgen_name("posix_spawnattr_set_persona_uid_np")
private func fk_posix_spawnattr_set_persona_uid_np(_ attr: UnsafeMutablePointer<posix_spawnattr_t?>, _ uid: uid_t) -> Int32
@_silgen_name("posix_spawnattr_set_persona_gid_np")
private func fk_posix_spawnattr_set_persona_gid_np(_ attr: UnsafeMutablePointer<posix_spawnattr_t?>, _ gid: gid_t) -> Int32
#endif

/// Performs narrowly-scoped file mutations for jailbreak-owned Filter Plists.
/// Direct writes are preferred when permitted. Otherwise, iOS persona 99 is used
/// and the child identity is verified as uid/gid 0 before any privileged command.
public struct JailbreakFileMutationExecutor: Sendable {
    private let fm: SendableFileManager
    public var fileManager: FileManager { fm.fileManager }
    private static let personaOverride: UInt32 = 1

    public init(fileManager: FileManager = .default) { self.fm = SendableFileManager(fileManager) }

    public func moveItem(at source: URL, to destination: URL, allowPrivilegedFallback: Bool = false) throws {
        if !allowPrivilegedFallback || canMutateDirectly {
            do { try fileManager.moveItem(at: source, to: destination); return }
            catch { guard allowPrivilegedFallback else { throw error } }
        }
        guard (try? fileManager.destinationOfSymbolicLink(atPath: source.path)) == nil,
              (try? fileManager.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw JailbreakFileMutationError.commandFailed("拒绝通过特权操作移动符号链接")
        }
        guard fileManager.fileExists(atPath: source.path) else {
            throw JailbreakFileMutationError.commandFailed("移动源文件不存在：\(source.path)")
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw JailbreakFileMutationError.commandFailed("移动目标已存在，拒绝覆盖：\(destination.path)")
        }
        // The active and disabled names must be siblings. This avoids a cross-volume
        // copy path and keeps the loader-visible state transition a single rename.
        guard source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL else {
            throw JailbreakFileMutationError.commandFailed("插件 Plist 启停只允许在同一注入目录内改名")
        }
        try runRootFileCommand("mv", arguments: [source.path, destination.path])
        guard !fileManager.fileExists(atPath: source.path), fileManager.fileExists(atPath: destination.path) else {
            throw JailbreakFileMutationError.commandFailed("root mv 返回成功，但文件状态未完成切换；源：\(source.path)，目标：\(destination.path)")
        }
    }

    public func removeItem(at url: URL, allowPrivilegedFallback: Bool = false) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        if !allowPrivilegedFallback || canMutateDirectly {
            do { try fileManager.removeItem(at: url); return }
            catch { guard allowPrivilegedFallback else { throw error } }
        }
        try runRootFileCommand("rm", arguments: ["-f", url.path])
    }

    /// Writes via a private temporary file, then copies to a sibling staging path
    /// and atomically renames it into place. Existing owner/group/mode are retained.
    public func write(_ data: Data, to destination: URL, preserving reference: URL? = nil, allowPrivilegedFallback: Bool = false) throws {
        if !allowPrivilegedFallback || canMutateDirectly {
            do { try data.write(to: destination, options: .atomic); return }
            catch { guard allowPrivilegedFallback else { throw error } }
        }

        #if canImport(Darwin)
        guard (try? fileManager.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw JailbreakFileMutationError.commandFailed("拒绝通过特权操作覆盖符号链接：\(destination.path)")
        }
        let referenceURL = reference ?? destination
        let attributes = try fileManager.attributesOfItem(atPath: referenceURL.path)
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        let uid = (attributes[.ownerAccountID] as? NSNumber)?.intValue ?? 0
        let gid = (attributes[.groupOwnerAccountID] as? NSNumber)?.intValue ?? 0
        let local = fileManager.temporaryDirectory.appendingPathComponent("filterkit-write-\(UUID().uuidString)")
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".filterkit-stage-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: local) }
        try data.write(to: local, options: .atomic)
        do {
            try runRootFileCommand("cp", arguments: [local.path, staged.path])
            try runRootFileCommand("chmod", arguments: [String(mode, radix: 8), staged.path])
            try runRootFileCommand("chown", arguments: ["\(uid):\(gid)", staged.path])
            try runRootFileCommand("mv", arguments: ["-f", staged.path, destination.path])
        } catch {
            try? runRootFileCommand("rm", arguments: ["-f", staged.path])
            throw error
        }
        #else
        throw JailbreakFileMutationError.privilegeUnavailable("当前平台不支持 iOS persona 99 文件写入；原始文件未修改。")
        #endif
    }

    private func runRootFileCommand(_ command: String, arguments: [String]) throws {
        #if canImport(Darwin)
        let executableCandidates = commandCandidates(command)
        guard let executable = executableCandidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            throw JailbreakFileMutationError.privilegeUnavailable("找不到系统文件操作命令：\(command)")
        }
        try verifyRootIdentity()
        let result = try spawn(executable, arguments: arguments)
        guard result.status == 0 else {
            let detail = result.stderr.isEmpty ? "无 stderr 输出" : result.stderr
            throw JailbreakFileMutationError.commandFailed("root \(command) 执行失败，退出码 \(result.status)；命令：\(executable) \(arguments.joined(separator: " "))；错误：\(detail)")
        }
        #else
        throw JailbreakFileMutationError.privilegeUnavailable("当前平台不支持 iOS persona 99 执行")
        #endif
    }

    #if canImport(Darwin)
    private func verifyRootIdentity() throws {
        let idPath = commandCandidates("id").first(where: { fileManager.isExecutableFile(atPath: $0) })
        guard let idPath else { throw JailbreakFileMutationError.privilegeUnavailable("找不到 id 身份验证命令") }
        let uid = try captureIdentity(executable: idPath, argument: "-u")
        let gid = try captureIdentity(executable: idPath, argument: "-g")
        guard uid == "0", gid == "0" else {
            throw JailbreakFileMutationError.privilegeUnavailable("persona 99 身份验证失败（uid=\(uid), gid=\(gid)）；拒绝修改系统插件文件。")
        }
    }

    private func captureIdentity(executable: String, argument: String) throws -> String {
        guard fileManager.isExecutableFile(atPath: executable) else {
            throw JailbreakFileMutationError.privilegeUnavailable("缺少身份验证命令 /usr/bin/id")
        }
        var pipeFD: [Int32] = [0, 0]
        guard pipe(&pipeFD) == 0 else { throw JailbreakFileMutationError.commandFailed("创建身份验证管道失败：\(errno)") }
        var writeDescriptorOpen = true
        defer { close(pipeFD[0]); if writeDescriptorOpen { close(pipeFD[1]) } }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw JailbreakFileMutationError.privilegeUnavailable("posix_spawnattr_init 失败") }
        defer { posix_spawnattr_destroy(&attributes) }
        let p = fk_posix_spawnattr_set_persona_np(&attributes, 99, Self.personaOverride)
        let u = fk_posix_spawnattr_set_persona_uid_np(&attributes, 0)
        let g = fk_posix_spawnattr_set_persona_gid_np(&attributes, 0)
        guard p == 0, u == 0, g == 0 else {
            throw JailbreakFileMutationError.privilegeUnavailable("persona 99 API 不可用（\(p), \(u), \(g)）")
        }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw JailbreakFileMutationError.commandFailed("初始化输出重定向失败") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipeFD[1], STDOUT_FILENO)
        posix_spawn_file_actions_addclose(&actions, pipeFD[0])
        let argvStrings = [executable, argument]
        var argv = argvStrings.map { strdup($0) } + [nil]
        defer { for item in argv { if let item { free(item) } } }
        var environment = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), strdup("DISABLE_TWEAKS=1"), nil]
        defer { for item in environment { if let item { free(item) } } }
        var pid: pid_t = 0
        let result = executable.withCString { path in
            argv.withUnsafeMutableBufferPointer { argvBuffer in
                environment.withUnsafeMutableBufferPointer { envBuffer in
                    posix_spawn(&pid, path, &actions, &attributes, argvBuffer.baseAddress!, envBuffer.baseAddress!)
                }
            }
        }
        guard result == 0 else { throw JailbreakFileMutationError.privilegeUnavailable("无法启动 persona 99 身份验证进程：\(result)") }
        close(pipeFD[1]); writeDescriptorOpen = false
        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 64)
        while true {
            let count = bytes.withUnsafeMutableBytes { buffer in read(pipeFD[0], buffer.baseAddress, buffer.count) }
            if count > 0 { output.append(contentsOf: bytes.prefix(count)); continue }
            if count == 0 { break }
            if errno == EINTR { continue }
            throw JailbreakFileMutationError.commandFailed("读取身份验证结果失败：\(errno)")
        }
        var waitStatus: Int32 = 0
        guard waitpid(pid, &waitStatus, 0) == pid, (waitStatus & 0x7f) == 0, ((waitStatus >> 8) & 0xff) == 0 else {
            throw JailbreakFileMutationError.privilegeUnavailable("persona 99 身份验证进程失败")
        }
        return String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func spawn(_ executable: String, arguments: [String]) throws -> (status: Int32, stderr: String) {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw JailbreakFileMutationError.privilegeUnavailable("posix_spawnattr_init 失败") }
        defer { posix_spawnattr_destroy(&attributes) }
        let p = fk_posix_spawnattr_set_persona_np(&attributes, 99, Self.personaOverride)
        let u = fk_posix_spawnattr_set_persona_uid_np(&attributes, 0)
        let g = fk_posix_spawnattr_set_persona_gid_np(&attributes, 0)
        guard p == 0, u == 0, g == 0 else { throw JailbreakFileMutationError.privilegeUnavailable("persona 99 API 不可用（\(p), \(u), \(g)）") }

        var pipeFD: [Int32] = [0, 0]
        guard pipe(&pipeFD) == 0 else { throw JailbreakFileMutationError.commandFailed("创建命令错误输出管道失败：\(errno)") }
        var writeDescriptorOpen = true
        defer { close(pipeFD[0]); if writeDescriptorOpen { close(pipeFD[1]) } }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw JailbreakFileMutationError.commandFailed("初始化命令输出重定向失败") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipeFD[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, pipeFD[0])
        posix_spawn_file_actions_addclose(&actions, pipeFD[1])

        let argvStrings = [executable] + arguments
        var argv = argvStrings.map { strdup($0) } + [nil]
        defer { for item in argv { if let item { free(item) } } }
        var environment = [strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin"), strdup("DISABLE_TWEAKS=1"), strdup("TMPDIR=/tmp"), nil]
        defer { for item in environment { if let item { free(item) } } }
        var pid: pid_t = 0
        let result = executable.withCString { path in
            argv.withUnsafeMutableBufferPointer { argvBuffer in
                environment.withUnsafeMutableBufferPointer { envBuffer in
                    posix_spawn(&pid, path, &actions, &attributes, argvBuffer.baseAddress!, envBuffer.baseAddress!)
                }
            }
        }
        guard result == 0 else { throw JailbreakFileMutationError.commandFailed("posix_spawn \(commandName(executable)) 失败：\(result)") }
        close(pipeFD[1]); writeDescriptorOpen = false

        var output = Data()
        var bytes = [UInt8](repeating: 0, count: 512)
        while true {
            let count = bytes.withUnsafeMutableBytes { buffer in read(pipeFD[0], buffer.baseAddress, buffer.count) }
            if count > 0 { output.append(contentsOf: bytes.prefix(count)); continue }
            if count == 0 { break }
            if errno == EINTR { continue }
            throw JailbreakFileMutationError.commandFailed("读取命令错误输出失败：\(errno)")
        }
        var waitStatus: Int32 = 0
        while true {
            let waited = waitpid(pid, &waitStatus, 0)
            if waited == pid { break }
            if waited == -1 && errno == EINTR { continue }
            throw JailbreakFileMutationError.commandFailed("waitpid 失败：\(errno)")
        }
        guard (waitStatus & 0x7f) == 0 else { throw JailbreakFileMutationError.commandFailed("文件操作进程被信号终止") }
        let status = (waitStatus >> 8) & 0xff
        let stderr = String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (status, stderr)
    }
    #endif

    private func commandCandidates(_ command: String) -> [String] {
        let root = RuntimeJailbreakPathProviders.rootHideJBRoot()
            ?? RuntimeJailbreakPathProviders.librootJBRoot()
            ?? RuntimeJailbreakPathProviders.executableAdjacentJBRoot()
        let rootCandidates: [String] = root.map { [$0 + "/usr/bin/" + command, $0 + "/usr/sbin/" + command] } ?? []
        let systemCandidates: [String]
        switch command {
        case "id": systemCandidates = ["/usr/bin/id", "/bin/id"]
        case "chown": systemCandidates = ["/usr/sbin/chown", "/usr/bin/chown", "/bin/chown"]
        default: systemCandidates = ["/bin/" + command, "/usr/bin/" + command]
        }
        // Prefer Apple's base-system utilities: Procursus binaries under jbroot may
        // have dynamic-library/rpath assumptions that are not present in the app's
        // sanitized DISABLE_TWEAKS child environment. Keep jbroot tools as fallback.
        return systemCandidates + rootCandidates
    }

    private var canMutateDirectly: Bool {
        #if canImport(Darwin)
        return geteuid() == 0
        #else
        return true
        #endif
    }

    private func commandName(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }
}

public enum JailbreakFileMutationError: Error, LocalizedError {
    case privilegeUnavailable(String)
    case commandFailed(String)
    public var errorDescription: String? {
        switch self {
        case .privilegeUnavailable(let message), .commandFailed(let message): return message
        }
    }
}
