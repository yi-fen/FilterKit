import Foundation

public enum RootHideDebConversionDecision: Equatable {
    case passThrough
    case convert
    case reject(String)

    /// RootHide Patcher's direct-conversion boundary: only a complete Debian
    /// package with Rootless arm64 architecture and an actual /var/jb payload is
    /// converted. Contradictory Rootless paths on unsupported architectures reject.
    public static func evaluate(environment: JailbreakEnvironment, architecture: String,
                                containsRootlessPayload: Bool) -> RootHideDebConversionDecision {
        let arch = architecture.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !containsRootlessPayload {
            if environment == .rootHide && arch == "iphoneos-arm64" {
                return .reject("DEB 标记为 iphoneos-arm64，但包内没有 /var/jb/ 文件布局，不能确认是 Rootless 包")
            }
            return .passThrough
        }

        // A payload explicitly rooted at /var/jb is Rootless-layout content.
        // Never send it unchanged into RootHide when Direct conversion cannot
        // safely handle its architecture.
        switch environment {
        case .rootless:
            return .passThrough
        case .unknown:
            return .reject("无法确认当前越狱环境，拒绝直接安装 Rootless DEB")
        case .rootful:
            return .reject("当前不是 RootHide 环境，不能安装 Rootless DEB")
        case .rootHide:
            guard arch == "iphoneos-arm64" else {
                return .reject("RootHide Direct 转换只支持含 /var/jb/ payload 的 iphoneos-arm64 DEB；当前架构：\(architecture)")
            }
            return .convert
        }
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
        let payloadPaths = DPKGInstaller.parsePayloadPaths(payloadListing)
        let containsRootlessPayload = payloadPaths.contains {
            $0 == "/var/jb" || $0.hasPrefix("/var/jb/")
        }
        switch RootHideDebConversionDecision.evaluate(environment: environment,
            architecture: architecture, containsRootlessPayload: containsRootlessPayload) {
        case .passThrough:
            return nil
        case .reject(let reason):
            throw PluginInstallError.commandFailed(reason)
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
