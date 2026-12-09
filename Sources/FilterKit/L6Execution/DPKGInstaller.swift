import Foundation

public struct DPKGInstallReceipt: Sendable, Equatable {
    public let package: DPKGPackageMetadata
    public let architecture: String?
    public let installedPaths: [String]
    public let message: String
}

public struct DPKGInstaller {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init()) {
        self.executor = executor
        self.commands = commands
    }

    /// Reads package identity before installation, then delegates the complete DEB
    /// to dpkg. Package identity is the unit of DPKG upgrade/removal ownership.
    public func install(_ deb: URL) throws -> DPKGInstallReceipt {
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        // A document-picker security scope belongs to the app process and is not
        // inherited by a persona-99 child. Stage the selected DEB in the app's own
        // temporary container before dpkg-deb/dpkg opens it.
        let stagedDeb = try Self.stageDebForPrivilegedProcess(deb)
        defer { try? FileManager.default.removeItem(at: stagedDeb) }
        let dpkgDebCandidates = commands.candidates(named: "dpkg-deb")
        let dpkgCandidates = commands.candidates(named: "dpkg")
        guard !dpkgDebCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前环境未找到 dpkg-deb")
        }
        guard !dpkgCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前环境未找到 dpkg")
        }
        let controlResult = try executor.runCaptureFirstAvailable(dpkgDebCandidates, arguments: ["--info", stagedDeb.path])
        guard controlResult.0 == 0 else {
            throw PluginInstallError.commandFailed("dpkg-deb --info 失败（exit \(controlResult.0)）：\(controlResult.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let payload = try executor.runCaptureFirstAvailable(dpkgDebCandidates, arguments: ["--contents", stagedDeb.path])
        guard payload.0 == 0 else { throw PluginInstallError.invalidDeb }

        // With no field-name arguments, dpkg-deb -f prints the complete control
        // stanza (including optional Name). Asking for named fields prints bare values
        // and cannot be parsed as RFC822 control data.
        let fields = try executor.runCaptureFirstAvailable(dpkgDebCandidates,
            arguments: ["-f", stagedDeb.path])
        guard fields.0 == 0 else { throw PluginInstallError.invalidDeb }
        let values = Self.parseControlFields(fields.1)
        guard let packageID = values["Package"], !packageID.isEmpty,
              let version = values["Version"], !version.isEmpty,
              let architecture = values["Architecture"], !architecture.isEmpty else {
            throw PluginInstallError.invalidDeb
        }

        let installResult = try executor.runCaptureFirstAvailable(dpkgCandidates, arguments: ["-i", stagedDeb.path])
        guard installResult.0 == 0 else {
            throw PluginInstallError.commandFailed("dpkg -i 失败（exit \(installResult.0)）：\(installResult.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return DPKGInstallReceipt(
            package: DPKGPackageMetadata(identifier: packageID, name: values["Name"],
                version: version, architecture: architecture),
            architecture: architecture,
            installedPaths: Self.parsePayloadPaths(payload.1),
            message: "DPKG 已完成安装：\(packageID)\(values["Version"].map { " (\($0))" } ?? "")"
        )
    }

    /// Removes a complete Debian package. DPKG package identity, not an individual
    /// dylib, is the atomic removal unit.
    public func remove(packageIdentifier: String) throws {
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        guard !packageIdentifier.isEmpty,
              packageIdentifier.range(of: "^[A-Za-z0-9][A-Za-z0-9+.-]*(:[A-Za-z0-9-]+)?$", options: .regularExpression) != nil else {
            throw PluginInstallError.commandFailed("无效的 Debian 包标识")
        }
        let candidates = commands.candidates(named: "dpkg")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 dpkg") }
        let removalResult = try executor.runCaptureFirstAvailable(candidates, arguments: ["-r", packageIdentifier])
        guard removalResult.0 == 0 else {
            throw PluginInstallError.commandFailed("dpkg -r \(packageIdentifier) 失败（exit \(removalResult.0)）：\(removalResult.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Copies a picker-provided DEB into the app container so the privileged child
    /// does not depend on a security-scoped URL extension from another process.
    static func stageDebForPrivilegedProcess(_ deb: URL,
                                             temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let fileManager = FileManager.default
        let values = try deb.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else { throw PluginInstallError.invalidDeb }
        let destination = temporaryDirectory.appendingPathComponent("filterkit-\(UUID().uuidString)-\(deb.lastPathComponent)")
        try fileManager.copyItem(at: deb, to: destination)
        return destination
    }

    /// dpkg-deb --contents prints one archive member per line; retain only payload
    /// paths, normalized to absolute filesystem paths for later inventory matching.
    public static func parsePayloadPaths(_ output: String) -> [String] {
        var paths = Set<String>()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let fields = rawLine.split(whereSeparator: \.isWhitespace)
            guard let rawPath = fields.last.map(String.init), rawPath.hasPrefix("./") || rawPath.hasPrefix("/") else { continue }
            let relative = rawPath.hasPrefix("./") ? String(rawPath.dropFirst(2)) : String(rawPath.dropFirst())
            guard !relative.isEmpty else { continue }
            let normalized = URL(fileURLWithPath: "/" + relative).standardizedFileURL.path
            paths.insert(normalized)
        }
        return paths.sorted()
    }

    public static func parseControlFields(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { result[key] = value }
        }
        return result
    }
}
