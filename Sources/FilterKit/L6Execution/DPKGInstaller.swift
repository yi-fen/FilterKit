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
    private let conversionEngine: RootHideConversionEngine
    private let paths: JailbreakPathProvider

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init(),
                rootHideConverter: RootHideDebConverter = .init(), paths: JailbreakPathProvider = .init()) {
        self.executor = executor
        self.commands = commands
        self.conversionEngine = RootHideConversionEngine(converter: rootHideConverter)
        self.paths = paths
    }

    /// Validates a complete Debian archive first. Only after Package/Version/
    /// Architecture and payload have been read successfully may the RootHide
    /// converter be considered. Native files and ZIPs never enter this method.
    public func install(_ deb: URL) throws -> DPKGInstallReceipt {
        try install(deb, reuseAuthorizedStage: false, integrityReport: nil)
    }

    /// Uses the immutable, app-owned snapshot created by AuthorizedInputStager.
    /// This avoids copying a selected DEB a second time before privileged DPKG execution.
    func installAuthorizedStage(_ deb: URL,
                                integrityReport: DebianPackageIntegrityReport? = nil) throws -> DPKGInstallReceipt {
        try install(deb, reuseAuthorizedStage: true, integrityReport: integrityReport)
    }

    private func install(_ deb: URL, reuseAuthorizedStage: Bool,
                         integrityReport: DebianPackageIntegrityReport?) throws -> DPKGInstallReceipt {
        _ = try executor.verifyRootIdentity(using: commands.candidates(named: "id"))
        let stagedDeb: URL
        if reuseAuthorizedStage {
            let values = try deb.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PluginInstallError.invalidDeb
            }
            stagedDeb = deb
        } else {
            stagedDeb = try Self.stageDebForPrivilegedProcess(deb)
        }
        defer {
            if !reuseAuthorizedStage { try? FileManager.default.removeItem(at: stagedDeb) }
        }
        let integrity = try integrityReport ?? DebianPackageIntegrityEngine().inspect(stagedDeb)
        guard integrity.classification == .completeDeb else {
            // Incomplete plugin DEBs are not silently converted to Native here.
            // That routing decision belongs to the unified installation router.
            throw PluginInstallError.invalidDeb
        }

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
        let convertedDeb = try conversionEngine.convertIfNeeded(stagedDeb, environment: environment,
            architecture: originalMetadata.architecture, payloadListing: originalMetadata.payloadListing)
        defer { if let convertedDeb { try? FileManager.default.removeItem(at: convertedDeb) } }

        let installDeb = convertedDeb ?? stagedDeb
        let finalMetadata: CompleteDebMetadata
        if convertedDeb != nil {
            do {
                finalMetadata = try Self.readCompleteDebMetadata(installDeb,
                    dpkgDebCandidates: dpkgDebCandidates, executor: executor)
            } catch {
                throw RootHideConversionFallbackError(sourceDebURL: stagedDeb,
                    reason: "转换产物元数据验证失败：\\(error.localizedDescription)")
            }
            guard finalMetadata.packageID == originalMetadata.packageID,
                  finalMetadata.architecture == "iphoneos-arm64e",
                  !Self.parsePayloadPaths(finalMetadata.payloadListing).contains(where: {
                      $0 == "/var/jb" || $0.hasPrefix("/var/jb/")
                  }) else {
                throw RootHideConversionFallbackError(sourceDebURL: stagedDeb,
                    reason: "转换产物校验失败：Package ID、Architecture 或 Payload 路径不符合预期",
                    stage: .convertedArtifactValidation)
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

    /// Extracts only top-level ar members explicitly identified as plugin files in
    /// an IncompletePluginDeb. This path never invokes dpkg-deb or DPKG.
    public func extractIncompletePluginDebComponents(from deb: URL,
        integrityReport: DebianPackageIntegrityReport? = nil) throws -> (workspaceURL: URL, components: [(dylibURL: URL, plistURL: URL?)]) {
        let report = try integrityReport ?? DebianPackageIntegrityEngine().inspect(deb)
        guard report.classification == .incompletePluginDeb else {
            throw PluginInstallError.invalidDeb
        }
        let data = try Data(contentsOf: deb, options: [.mappedIfSafe])
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKit-IncompleteDEB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            var extracted: [String: URL] = [:]
            for member in report.members {
                let ext = URL(fileURLWithPath: member.name).pathExtension.lowercased()
                guard ext == "dylib" || ext == "plist" else { continue }
                let basename = URL(fileURLWithPath: member.name).lastPathComponent
                guard basename == member.name, !basename.isEmpty,
                      extracted[basename.lowercased()] == nil,
                      member.dataOffset <= UInt64(data.count),
                      member.size <= UInt64(data.count),
                      member.dataOffset + member.size <= UInt64(data.count),
                      member.size > 0, member.size <= 128 * 1024 * 1024 else {
                    throw PluginInstallError.unsupportedInput
                }
                let start = Int(member.dataOffset)
                let payload = Data(data[start..<(start + Int(member.size))])
                let destination = workspace.appendingPathComponent(basename)
                try payload.write(to: destination, options: .atomic)
                extracted[basename.lowercased()] = destination
            }
            let dylibs = extracted.values.filter { $0.pathExtension.lowercased() == "dylib" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !dylibs.isEmpty else { throw PluginInstallError.unsupportedInput }
            let components = try dylibs.map { dylib -> (dylibURL: URL, plistURL: URL?) in
                let handle = try FileHandle(forReadingFrom: dylib)
                let magic = Array(try handle.read(upToCount: 4) ?? Data())
                try? handle.close()
                let validMagics: [[UInt8]] = [
                    [0xFE,0xED,0xFA,0xCE], [0xCE,0xFA,0xED,0xFE],
                    [0xFE,0xED,0xFA,0xCF], [0xCF,0xFA,0xED,0xFE],
                    [0xCA,0xFE,0xBA,0xBE], [0xBE,0xBA,0xFE,0xCA],
                    [0xCA,0xFE,0xBA,0xBF], [0xBF,0xBA,0xFE,0xCA]
                ]
                guard validMagics.contains(magic) else { throw PluginInstallError.invalidMachO }
                let plistName = dylib.deletingPathExtension().lastPathComponent + ".plist"
                return (dylib, extracted[plistName.lowercased()])
            }
            return (workspace, components)
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    /// Extracts plugin candidates after an eligible conversion-stage failure.
    /// It does not re-inspect, re-route, convert, or install the DEB.
    public func extractNativeFallbackComponents(from deb: URL) throws -> (workspaceURL: URL, dylibs: [URL]) {
        let candidates = commands.candidates(named: "dpkg-deb")
        guard !candidates.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 dpkg-deb") }
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKit-NativeFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            let result = try executor.runCaptureFirstAvailable(candidates,
                arguments: ["-x", deb.path, workspace.path])
            guard result.0 == 0 else {
                throw PluginInstallError.commandFailed("提取 DEB 插件组件失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            let validMagics: [[UInt8]] = [[0xFE,0xED,0xFA,0xCE], [0xCE,0xFA,0xED,0xFE],
                [0xFE,0xED,0xFA,0xCF], [0xCF,0xFA,0xED,0xFE],
                [0xCA,0xFE,0xBA,0xBE], [0xBE,0xBA,0xFE,0xCA],
                [0xCA,0xFE,0xBA,0xBF], [0xBF,0xBA,0xFE,0xCA]]
            var dylibs: [URL] = []
            if let enumerator = FileManager.default.enumerator(at: workspace,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]) {
                for case let file as URL in enumerator where file.pathExtension.lowercased() == "dylib" {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    let handle = try FileHandle(forReadingFrom: file)
                    let magic = Array(try handle.read(upToCount: 4) ?? Data())
                    try? handle.close()
                    if validMagics.contains(magic) { dylibs.append(file) }
                }
            }
            guard !dylibs.isEmpty else { throw PluginInstallError.unsupportedInput }
            return (workspace, dylibs.sorted { $0.path < $1.path })
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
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
