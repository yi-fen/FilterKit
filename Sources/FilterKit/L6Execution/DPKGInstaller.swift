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
    private let rootHideConverter: RootHideDebConverter
    private let paths: JailbreakPathProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init(),
                rootHideConverter: RootHideDebConverter = .init(), paths: JailbreakPathProvider = .init()) {
        self.executor = executor
        self.commands = commands
        self.rootHideConverter = rootHideConverter
        self.paths = paths
    }

    /// Validates a complete Debian archive first. Only after Package/Version/
    /// Architecture and payload have been read successfully may the RootHide
    /// converter be considered. Native files and ZIPs never enter this method.
    public func install(_ deb: URL) throws -> DPKGInstallReceipt {
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let stagedDeb = try Self.stageDebForPrivilegedProcess(deb)
        defer { try? FileManager.default.removeItem(at: stagedDeb) }
        try Self.validateArArchive(stagedDeb)

        let dpkgDebCandidates = commands.candidates(named: "dpkg-deb")
        let dpkgCandidates = commands.candidates(named: "dpkg")
        guard !dpkgDebCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前环境未找到 dpkg-deb")
        }
        guard !dpkgCandidates.isEmpty else {
            throw PluginInstallError.commandFailed("当前环境未找到 dpkg")
        }

        let originalMetadata = try Self.readCompleteDebMetadata(stagedDeb, dpkgDebCandidates: dpkgDebCandidates,
                                                                  executor: executor)
        let environment = paths.resolve("/usr/bin/dpkg")?.environment ?? .unknown
        let convertedDeb = try rootHideConverter.convertIfNeeded(stagedDeb, environment: environment,
            architecture: originalMetadata.architecture, payloadListing: originalMetadata.payloadListing)
        defer { if let convertedDeb { try? FileManager.default.removeItem(at: convertedDeb) } }

        let installDeb = convertedDeb ?? stagedDeb
        let finalMetadata: CompleteDebMetadata
        if convertedDeb != nil {
            finalMetadata = try Self.readCompleteDebMetadata(installDeb, dpkgDebCandidates: dpkgDebCandidates,
                                                              executor: executor)
            guard finalMetadata.packageID == originalMetadata.packageID,
                  finalMetadata.architecture == "iphoneos-arm64e",
                  !Self.parsePayloadPaths(finalMetadata.payloadListing).contains(where: {
                      $0 == "/var/jb" || $0.hasPrefix("/var/jb/")
                  }) else {
                throw PluginInstallError.commandFailed("RootHide 转换产物校验失败：Package ID 或 Architecture 不符合预期")
            }
        } else {
            finalMetadata = originalMetadata
        }

        let installResult = try executor.runCaptureFirstAvailable(dpkgCandidates,
            arguments: ["-i", installDeb.path])
        guard installResult.0 == 0 else {
            throw PluginInstallError.commandFailed("dpkg -i 失败（exit \(installResult.0)）：\(installResult.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let conversionMessage = convertedDeb == nil ? "" : "（Rootless DEB 已转换为 RootHide 格式）"
        return DPKGInstallReceipt(
            package: DPKGPackageMetadata(identifier: finalMetadata.packageID, version: finalMetadata.version),
            architecture: finalMetadata.architecture,
            installedPaths: Self.parsePayloadPaths(finalMetadata.payloadListing),
            message: "DPKG 已完成安装\(conversionMessage)：\(finalMetadata.packageID)\(finalMetadata.version.map { " (\($0))" } ?? "")"
        )
    }

    private struct CompleteDebMetadata {
        let packageID: String
        let version: String?
        let architecture: String
        let payloadListing: String
    }

    private static func readCompleteDebMetadata(_ deb: URL, dpkgDebCandidates: [String],
                                                executor: RootCommandExecutor) throws -> CompleteDebMetadata {
        let info = try executor.runCaptureFirstAvailable(dpkgDebCandidates, arguments: ["--info", deb.path])
        guard info.0 == 0 else {
            throw PluginInstallError.commandFailed("dpkg-deb --info 失败（exit \(info.0)）：\(info.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let payload = try executor.runCaptureFirstAvailable(dpkgDebCandidates, arguments: ["--contents", deb.path])
        guard payload.0 == 0 else { throw PluginInstallError.invalidDeb }
        let fields = try executor.runCaptureFirstAvailable(dpkgDebCandidates,
            arguments: ["-f", deb.path, "Package", "Version", "Architecture"])
        guard fields.0 == 0 else { throw PluginInstallError.invalidDeb }
        let values = parseControlFields(fields.1)
        guard let packageID = values["Package"],
              packageID.range(of: "^[A-Za-z0-9][A-Za-z0-9+.-]*$", options: .regularExpression) != nil,
              let version = values["Version"], !version.isEmpty,
              let architecture = values["Architecture"], !architecture.isEmpty else {
            throw PluginInstallError.invalidDeb
        }
        return CompleteDebMetadata(packageID: packageID, version: version,
                                    architecture: architecture, payloadListing: payload.1)
    }

    static func validateArArchive(_ deb: URL) throws {
        let handle = try FileHandle(forReadingFrom: deb)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 8) ?? Data()
        guard magic == Data("!<arch>\n".utf8) else { throw PluginInstallError.invalidDeb }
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
        let values = try deb.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PluginInstallError.invalidDeb
        }
        let root = temporaryDirectory.standardizedFileURL.path
        let candidate = deb.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        // AuthorizedInputStager has already copied picker/provider input into this
        // private workspace. Reuse it; external callers still receive a safe copy.
        if candidate.hasPrefix(prefix) { return deb }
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
