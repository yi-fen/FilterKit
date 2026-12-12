import Foundation

public enum RootHideDebConversionDecision: Equatable {
    case passThrough
    case convert

    /// Conversion is intentionally narrow: only a pure /var/jb payload in a
    /// RootHide environment with iphoneos-arm64 is transformed. All other
    /// complete DEBs remain on the ordinary DPKG path.
    public static func evaluate(environment: JailbreakEnvironment, architecture: String,
                                payloadLayout: RootlessPayloadLayout) -> RootHideDebConversionDecision {
        let arch = architecture.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard environment == .rootHide, arch == "iphoneos-arm64",
              payloadLayout == .standardVarJB else { return .passThrough }
        return .convert
    }
}

/// Converts only a previously validated complete Rootless DEB. Native dylib,
/// plist and ZIP routes never call this type. The original archive is preserved.
public struct RootHideDebConverter {
    private let executor: RootCommandExecutor
    private let commands: SystemCommandProvider
    private let toolProvider: RootHideMachOToolProvider
    private let fileManager: FileManager

    public init(executor: RootCommandExecutor = .init(), commands: SystemCommandProvider = .init(),
                toolProvider: RootHideMachOToolProvider? = nil, fileManager: FileManager = .default) {
        self.executor = executor
        self.commands = commands
        self.toolProvider = toolProvider ?? RootHideMachOToolProvider(commands: commands, fileManager: fileManager)
        self.fileManager = fileManager
    }

    /// `architecture` and `payloadListing` must come from dpkg-deb after the
    /// caller has successfully validated the complete Debian archive/control data.
    public func convertIfNeeded(_ deb: URL, environment: JailbreakEnvironment,
                                architecture: String, payloadListing: String) throws -> URL? {
        let layout = RootlessPayloadLayoutAnalyzer().analyze(payloadListing: payloadListing)
        switch RootHideDebConversionDecision.evaluate(environment: environment,
            architecture: architecture, payloadLayout: layout.layout) {
        case .passThrough:
            return nil
        case .convert:
            break
        }

        guard let script = Bundle.module.url(forResource: "rootless-to-roothide-deb", withExtension: "sh") else {
            throw PluginInstallError.commandFailed("FilterKit RootHide DEB 转换脚本缺失")
        }
        let bash = commands.candidates(named: "bash")
        guard !bash.isEmpty else { throw PluginInstallError.commandFailed("当前环境未找到 bash") }
        let otool = try toolProvider.candidates(named: "otool")
        let installNameTool = try toolProvider.candidates(named: "install_name_tool")
        guard let otoolPath = otool.first, let installNameToolPath = installNameTool.first else {
            throw PluginInstallError.commandFailed("缺少 RootHide 转换所需的 otool / install_name_tool")
        }
        guard !commands.candidates(named: "ldid").isEmpty else {
            throw PluginInstallError.commandFailed("当前环境未找到 ldid，无法重签名转换后的 Mach-O")
        }

        let output = fileManager.temporaryDirectory
            .appendingPathComponent("FilterKit-RootHide-\(UUID().uuidString)-\(deb.lastPathComponent)")
        let result = try executor.runCaptureFirstAvailable(bash,
            arguments: [script.path, deb.path, output.path, otoolPath, installNameToolPath])
        guard result.0 == 0, fileManager.fileExists(atPath: output.path) else {
            try? fileManager.removeItem(at: output)
            throw PluginInstallError.commandFailed(
                "Rootless DEB 转换失败（exit \(result.0)）：\(result.1.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return output
    }
}
