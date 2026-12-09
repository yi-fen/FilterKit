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

public struct RootExecutionIdentity: Sendable, Equatable {
    public let uid: Int
    public let gid: Int

    public static func parse(uidOutput: String, gidOutput: String) -> RootExecutionIdentity? {
        let uidText = uidOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let gidText = gidOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uid = Int(uidText), let gid = Int(gidText) else { return nil }
        return RootExecutionIdentity(uid: uid, gid: gid)
    }
}

public struct RootCommandExecutor {
    private static let personaOverrideFlag: UInt32 = 1 // POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE
    private enum SpawnFailure: Error { case code(Int32) }

    public init() {}

    @discardableResult
    public func run(_ executable: String, arguments: [String]) throws -> Int32 {
        do {
            return try spawnAndWait(executable, arguments: arguments)
        } catch let SpawnFailure.code(code) {
            throw PluginInstallError.commandFailed("posix_spawn \(executable) 返回 \(code)")
        }
    }

    /// Tries alternate bootstrap/system locations only when the executable itself
    /// cannot be spawned. A command that starts and returns a non-zero exit code is
    /// treated as a real command failure; it does not fall through to another binary.
    @discardableResult
    public func runFirstAvailable(_ executables: [String], arguments: [String]) throws -> Int32 {
        guard !executables.isEmpty else { throw PluginInstallError.commandFailed("没有可用的命令路径") }
        var spawnErrors: [String] = []
        for executable in executables {
            do {
                return try spawnAndWait(executable, arguments: arguments)
            } catch let SpawnFailure.code(code) {
                spawnErrors.append("\(executable):\(code)")
            }
        }
        throw PluginInstallError.commandFailed("所有命令路径均无法启动：" + spawnErrors.joined(separator: "; "))
    }

    /// Captures command output for read-only system queries such as dpkg-query.
    /// It uses the same persona-99 execution context as mutating DPKG operations.
    public func runCaptureFirstAvailable(_ executables: [String], arguments: [String]) throws -> (Int32, String) {
        #if canImport(Darwin)
        guard !executables.isEmpty else { throw PluginInstallError.commandFailed("没有可用的命令路径") }
        var spawnErrors: [String] = []
        for executable in executables {
            do { return try spawnAndCapture(executable, arguments: arguments) }
            catch let SpawnFailure.code(code) { spawnErrors.append("\(executable):\(code)") }
        }
        throw PluginInstallError.commandFailed("所有命令路径均无法启动：" + spawnErrors.joined(separator: "; "))
        #else
        throw PluginInstallError.privilegeExecutionUnavailable("当前构建平台不支持 iOS persona 99 执行")
        #endif
    }

    /// Verifies the effective identity after entering persona 99. Merely receiving
    /// success from posix_spawn attribute setters is not proof that the child runs
    /// with the requested uid/gid; mutating operations must verify the child context.
    public func verifyRootIdentity(using executables: [String]) throws -> RootExecutionIdentity {
        let uidResult = try runCaptureFirstAvailable(executables, arguments: ["-u"])
        let gidResult = try runCaptureFirstAvailable(executables, arguments: ["-g"])
        guard uidResult.0 == 0, gidResult.0 == 0,
              let identity = RootExecutionIdentity.parse(uidOutput: uidResult.1, gidOutput: gidResult.1) else {
            throw PluginInstallError.privilegeExecutionUnavailable(
                "persona 99 身份验证失败（uid 状态：\(uidResult.0)，gid 状态：\(gidResult.0)；uid 输出：\(uidResult.1.trimmingCharacters(in: .whitespacesAndNewlines))；gid 输出：\(gidResult.1.trimmingCharacters(in: .whitespacesAndNewlines))）")
        }
        guard identity.uid == 0, identity.gid == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable(
                "persona 99 子进程并非 root（实际 uid=\(identity.uid)，gid=\(identity.gid)）")
        }
        return identity
    }

    /// Build a bootstrap-aware PATH for dpkg maintainer scripts and child utilities.
    /// All prefixes are resolved dynamically; no fixed /var/jb assumption is made.
    private func executionEnvironment(for executable: String) -> [String: String] {
        var values = ProcessInfo.processInfo.environment
        let resolver = JailbreakPathProvider()
        var directories: [String] = [URL(fileURLWithPath: executable).deletingLastPathComponent().path]
        for logical in ["/usr/bin", "/usr/sbin", "/bin", "/sbin"] {
            if let resolved = resolver.resolve(logical)?.physicalPath, !directories.contains(resolved) {
                directories.append(resolved)
            }
        }
        if let inherited = values["PATH"], !inherited.isEmpty {
            for item in inherited.split(separator: ":").map(String.init) where !directories.contains(item) {
                directories.append(item)
            }
        }
        values["PATH"] = directories.joined(separator: ":")
        values["DISABLE_TWEAKS"] = "1"
        values["LC_ALL"] = "C"
        return values
    }

    #if canImport(Darwin)
    private func spawnAndCapture(_ executable: String, arguments: [String]) throws -> (Int32, String) {
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw PluginInstallError.commandFailed("创建命令输出管道失败") }
        let readFD = descriptors[0], writeFD = descriptors[1]
        var writeDescriptorOpen = true
        defer { close(readFD); if writeDescriptorOpen { close(writeFD) } }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw PluginInstallError.privilegeExecutionUnavailable("posix_spawnattr_init") }
        defer { posix_spawnattr_destroy(&attributes) }
        let personaResult = fk_posix_spawnattr_set_persona_np(&attributes, 99, Self.personaOverrideFlag)
        let uidResult = fk_posix_spawnattr_set_persona_uid_np(&attributes, 0)
        let gidResult = fk_posix_spawnattr_set_persona_gid_np(&attributes, 0)
        guard personaResult == 0, uidResult == 0, gidResult == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable("persona 99 API 返回错误 (\(personaResult), \(uidResult), \(gidResult))")
        }

        var actions = posix_spawn_file_actions_t()
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw PluginInstallError.commandFailed("初始化文件动作失败") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, readFD)
        posix_spawn_file_actions_addclose(&actions, writeFD)

        let argvStrings = [executable] + arguments
        var argv = argvStrings.map { strdup($0) } + [nil]
        defer { for pointer in argv { if let pointer { free(pointer) } } }
        var environmentValues = executionEnvironment(for: executable)
        var environment: [UnsafeMutablePointer<CChar>?] = environmentValues.map { strdup("\($0.key)=\($0.value)") }
        environment.append(nil)
        defer { for pointer in environment { if let pointer { free(pointer) } } }

        var pid: pid_t = 0
        let spawnResult = executable.withCString { path in
            argv.withUnsafeMutableBufferPointer { argvBuffer in
                environment.withUnsafeMutableBufferPointer { envBuffer in
                    posix_spawn(&pid, path, &actions, &attributes, argvBuffer.baseAddress!, envBuffer.baseAddress!)
                }
            }
        }
        guard spawnResult == 0 else { throw SpawnFailure.code(spawnResult) }
        close(writeFD)
        writeDescriptorOpen = false

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(readFD, bytes.baseAddress, bytes.count)
            }
            if count > 0 { data.append(contentsOf: buffer.prefix(count)); continue }
            if count == 0 { break }
            if errno == EINTR { continue }
            throw PluginInstallError.commandFailed("读取命令输出失败：\(errno)")
        }
        var status: Int32 = 0
        while true {
            let waited = waitpid(pid, &status, 0)
            if waited == pid { break }
            if waited == -1 && errno == EINTR { continue }
            throw PluginInstallError.commandFailed("waitpid \(errno)")
        }
        guard (status & 0x7f) == 0 else { throw PluginInstallError.commandFailed("进程被信号终止：\(status & 0x7f)") }
        return ((status >> 8) & 0xff, String(data: data, encoding: .utf8) ?? "")
    }
    #endif

    private func spawnAndWait(_ executable: String, arguments: [String]) throws -> Int32 {
        #if canImport(Darwin)
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable("posix_spawnattr_init")
        }
        defer { posix_spawnattr_destroy(&attributes) }

        let personaResult = fk_posix_spawnattr_set_persona_np(&attributes, 99, Self.personaOverrideFlag)
        let uidResult = fk_posix_spawnattr_set_persona_uid_np(&attributes, 0)
        let gidResult = fk_posix_spawnattr_set_persona_gid_np(&attributes, 0)
        guard personaResult == 0, uidResult == 0, gidResult == 0 else {
            throw PluginInstallError.privilegeExecutionUnavailable(
                "persona 99 API 返回错误 (\(personaResult), \(uidResult), \(gidResult))")
        }

        let argvStrings = [executable] + arguments
        var argv = argvStrings.map { strdup($0) } + [nil]
        defer { for pointer in argv { if let pointer { free(pointer) } } }
        var environmentValues = executionEnvironment(for: executable)
        var environment: [UnsafeMutablePointer<CChar>?] = environmentValues.map { strdup("\($0.key)=\($0.value)") }
        environment.append(nil)
        defer { for pointer in environment { if let pointer { free(pointer) } } }

        var pid: pid_t = 0
        let spawnResult = executable.withCString { path in
            argv.withUnsafeMutableBufferPointer { argvBuffer in
                environment.withUnsafeMutableBufferPointer { envBuffer in
                    posix_spawn(&pid, path, nil, &attributes, argvBuffer.baseAddress!, envBuffer.baseAddress!)
                }
            }
        }
        guard spawnResult == 0 else { throw SpawnFailure.code(spawnResult) }

        var status: Int32 = 0
        while true {
            let waited = waitpid(pid, &status, 0)
            if waited == pid { break }
            if waited == -1 && errno == EINTR { continue }
            throw PluginInstallError.commandFailed("waitpid \(errno)")
        }
        guard (status & 0x7f) == 0 else {
            throw PluginInstallError.commandFailed("进程被信号终止：\(status & 0x7f)")
        }
        return (status >> 8) & 0xff
        #else
        throw PluginInstallError.privilegeExecutionUnavailable("当前构建平台不支持 iOS persona 99 执行")
        #endif
    }
}
