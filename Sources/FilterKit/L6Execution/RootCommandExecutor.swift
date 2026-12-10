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

    /// Parses the single-call output of BSD `id` (uid=0(root) gid=0(wheel) ...).
    public static func parse(idOutput: String) -> RootExecutionIdentity? {
        let fields = idOutput.split(whereSeparator: { $0.isWhitespace })
        func value(for key: String) -> Int? {
            guard let field = fields.first(where: { $0.hasPrefix(key + "=") }) else { return nil }
            let value = field.dropFirst(key.count + 1).prefix { $0.isNumber }
            return Int(value)
        }
        guard let uid = value(for: "uid"), let gid = value(for: "gid") else { return nil }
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

    /// Streams a user-authorized source file directly into a root-owned destination
    /// file. The app process opens/reads the source while its security scope is active;
    /// the persona-99 child only receives bytes over a socket and never touches the
    /// external provider/container URL. No app-container copy is created.
    @discardableResult
    public func streamFile(from sourceURL: URL, to destinationPath: String, using executables: [String]) throws -> UInt64 {
        #if canImport(Darwin)
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: sourceURL) }
        catch { throw PluginInstallError.commandFailed("读取外部文件失败（\(sourceURL.lastPathComponent)）：\(error.localizedDescription)") }
        defer { try? handle.close() }
        return try stream(to: destinationPath, using: executables) {
            guard let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty else { return nil }
            return data
        }
        #else
        throw PluginInstallError.privilegeExecutionUnavailable("当前平台不支持 persona 99 流式部署")
        #endif
    }

    /// Streams generated plist bytes through the same privileged handoff.
    @discardableResult
    public func streamData(_ data: Data, to destinationPath: String, using executables: [String]) throws -> UInt64 {
        #if canImport(Darwin)
        var offset = 0
        return try stream(to: destinationPath, using: executables) {
            guard offset < data.count else { return nil }
            let end = min(offset + 64 * 1024, data.count)
            let chunk = data.subdata(in: offset..<end)
            offset = end
            return chunk
        }
        #else
        throw PluginInstallError.privilegeExecutionUnavailable("当前平台不支持 persona 99 流式部署")
        #endif
    }

    #if canImport(Darwin)
    private func stream(
        to destinationPath: String,
        using executables: [String],
        nextChunk: () throws -> Data?
    ) throws -> UInt64 {
        guard !executables.isEmpty else { throw PluginInstallError.commandFailed("当前 Bootstrap 缺少 cat，无法接收插件数据") }
        var sockets: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw PluginInstallError.commandFailed("创建特权文件数据通道失败：\(errno)")
        }
        let parentSocket = sockets[0]
        let childSocket = sockets[1]
        var noSignal: Int32 = 1
        guard setsockopt(parentSocket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            close(parentSocket); close(childSocket)
            throw PluginInstallError.commandFailed("设置文件数据通道失败：\(errno)")
        }

        var spawnedPID: pid_t = 0
        var spawnErrors: [String] = []
        for executable in executables {
            var attributes: posix_spawnattr_t?
            guard posix_spawnattr_init(&attributes) == 0 else { break }
            defer { posix_spawnattr_destroy(&attributes) }
            let persona = fk_posix_spawnattr_set_persona_np(&attributes, 99, Self.personaOverrideFlag)
            let uid = fk_posix_spawnattr_set_persona_uid_np(&attributes, 0)
            let gid = fk_posix_spawnattr_set_persona_gid_np(&attributes, 0)
            guard persona == 0, uid == 0, gid == 0 else {
                close(parentSocket); close(childSocket)
                throw PluginInstallError.privilegeExecutionUnavailable("persona 99 数据接收身份设置失败（\(persona), \(uid), \(gid)）")
            }

            var actions: posix_spawn_file_actions_t?
            guard posix_spawn_file_actions_init(&actions) == 0 else { continue }
            defer { posix_spawn_file_actions_destroy(&actions) }
            let action1 = posix_spawn_file_actions_adddup2(&actions, childSocket, STDIN_FILENO)
            let action2 = destinationPath.withCString { posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, $0, O_WRONLY | O_CREAT | O_TRUNC, 0o600) }
            let action3 = posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addclose(&actions, parentSocket)
            posix_spawn_file_actions_addclose(&actions, childSocket)
            guard action1 == 0, action2 == 0, action3 == 0 else {
                spawnErrors.append("\(executable):file-actions")
                continue
            }

            let argvStrings = [executable]
            var argv = argvStrings.map { strdup($0) } + [nil]
            defer { for pointer in argv { if let pointer { free(pointer) } } }
            let environmentValues = executionEnvironment(for: executable)
            var environment: [UnsafeMutablePointer<CChar>?] = environmentValues.map { strdup("\($0.key)=\($0.value)") }
            environment.append(nil)
            defer { for pointer in environment { if let pointer { free(pointer) } } }
            let result = executable.withCString { path in
                argv.withUnsafeMutableBufferPointer { av in
                    environment.withUnsafeMutableBufferPointer { env in
                        posix_spawn(&spawnedPID, path, &actions, &attributes, av.baseAddress!, env.baseAddress!)
                    }
                }
            }
            if result == 0 { break }
            spawnErrors.append("\(executable):\(result)")
        }
        guard spawnedPID > 0 else {
            close(parentSocket); close(childSocket)
            throw PluginInstallError.commandFailed("无法启动 persona 99 文件接收进程：\(spawnErrors.joined(separator: "; "))")
        }
        close(childSocket)

        var total: UInt64 = 0
        var streamError: Error?
        do {
            while let chunk = try nextChunk() {
                if chunk.isEmpty { continue }
                try chunk.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    var sent = 0
                    while sent < rawBuffer.count {
                        let count = send(parentSocket, base.advanced(by: sent), rawBuffer.count - sent, 0)
                        if count > 0 { sent += count; continue }
                        if count < 0 && errno == EINTR { continue }
                        throw PluginInstallError.commandFailed("插件数据传输中断（send errno=\(errno)）")
                    }
                }
                total += UInt64(chunk.count)
            }
        } catch { streamError = error }
        shutdown(parentSocket, SHUT_WR)
        close(parentSocket)

        var status: Int32 = 0
        while true {
            let waited = waitpid(spawnedPID, &status, 0)
            if waited == spawnedPID { break }
            if waited == -1 && errno == EINTR { continue }
            if streamError == nil { streamError = PluginInstallError.commandFailed("等待特权文件接收进程失败：\(errno)") }
            break
        }
        if let streamError { throw streamError }
        guard (status & 0x7f) == 0, ((status >> 8) & 0xff) == 0 else {
            throw PluginInstallError.commandFailed("特权文件接收失败（进程状态：\(status)）")
        }
        guard total > 0 else { throw PluginInstallError.commandFailed("插件文件为空，拒绝部署：\(destinationPath)") }
        return total
    }
    #endif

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
        let result = try runCaptureFirstAvailable(executables, arguments: [])
        guard result.0 == 0,
              let identity = RootExecutionIdentity.parse(idOutput: result.1) else {
            throw PluginInstallError.privilegeExecutionUnavailable(
                "persona 99 身份验证失败（exit：\(result.0)；输出：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))）")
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

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw PluginInstallError.commandFailed("初始化文件动作失败") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, writeFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, writeFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, readFD)
        posix_spawn_file_actions_addclose(&actions, writeFD)

        let argvStrings = [executable] + arguments
        var argv = argvStrings.map { strdup($0) } + [nil]
        defer { for pointer in argv { if let pointer { free(pointer) } } }
        let environmentValues = executionEnvironment(for: executable)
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
        let environmentValues = executionEnvironment(for: executable)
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
