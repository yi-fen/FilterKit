import Foundation

public enum PluginInputKind: String, Sendable, Equatable, Codable {
    case dylib, plist, zip, deb, unsupported
}

public enum PluginInstallRoute: Sendable, Equatable {
    case nativeFiles
    case dpkg
}

public struct PluginInspectionComponent: Sendable, Equatable {
    public let pluginIdentifier: String
    public let dylibURL: URL
    public let plistURL: URL?
    public let generatedPlist: Data

    public init(pluginIdentifier: String, dylibURL: URL, plistURL: URL?, generatedPlist: Data) {
        self.pluginIdentifier = pluginIdentifier
        self.dylibURL = dylibURL
        self.plistURL = plistURL
        self.generatedPlist = generatedPlist
    }
}

public struct PluginInspection: Sendable, Equatable {
    public let sourceURL: URL
    public let kind: PluginInputKind
    public let route: PluginInstallRoute?
    public let pluginIdentifier: String
    public let dylibURL: URL?
    public let plistURL: URL?
    public let generatedPlist: Data?
    public let workspaceURL: URL?
    public let additionalComponents: [PluginInspectionComponent]
    /// True only when the integrity engine classified this DEB as an incomplete
    /// plugin archive with directly extractable plugin members.
    public let confirmedIncompletePluginDeb: Bool

    public init(sourceURL: URL, kind: PluginInputKind, route: PluginInstallRoute?, pluginIdentifier: String,
                dylibURL: URL? = nil, plistURL: URL? = nil, generatedPlist: Data? = nil,
                workspaceURL: URL? = nil, additionalComponents: [PluginInspectionComponent] = [],
                confirmedIncompletePluginDeb: Bool = false) {
        self.sourceURL = sourceURL; self.kind = kind; self.route = route
        self.pluginIdentifier = pluginIdentifier; self.dylibURL = dylibURL
        self.plistURL = plistURL; self.generatedPlist = generatedPlist; self.workspaceURL = workspaceURL
        self.additionalComponents = additionalComponents
        self.confirmedIncompletePluginDeb = confirmedIncompletePluginDeb
    }
}


/// Carries an explicitly eligible RootHide conversion-stage failure back to the
/// application layer. It is never used for DPKG execution or input inspection.
public struct RootHideConversionFallbackError: Error, LocalizedError {
    public enum Stage: Sendable, Equatable {
        case rootHideConversion
        case convertedArtifactValidation
    }

    public let sourceDebURL: URL
    public let reason: String
    public let stage: Stage

    public init(sourceDebURL: URL, reason: String, stage: Stage = .rootHideConversion) {
        self.sourceDebURL = sourceDebURL
        self.reason = reason
        self.stage = stage
    }

    public var errorDescription: String? {
        "RootHide 转换阶段失败，允许尝试 Native 降级：\(reason)"
    }
}

public enum PluginInstallStatus: String, Sendable, Equatable {
    case deployed, installedByDPKG, failed
}

public struct PluginInstallResult: Sendable, Equatable {
    public let status: PluginInstallStatus
    public let pluginIdentifier: String
    public let installedPaths: [String]
    public let message: String
    public let dpkgPackage: DPKGPackageMetadata?
    public init(status: PluginInstallStatus, pluginIdentifier: String, installedPaths: [String] = [],
                message: String, dpkgPackage: DPKGPackageMetadata? = nil) {
        self.status = status; self.pluginIdentifier = pluginIdentifier
        self.installedPaths = installedPaths; self.message = message
        self.dpkgPackage = dpkgPackage
    }
}

public enum PluginInstallError: Error, LocalizedError, Equatable {
    case unsupportedInput
    case invalidMachO
    case invalidFilterPlist
    case missingDylibPair
    case invalidDeb
    case targetBundleIdentifierMissing
    case injectionDirectoryUnavailable
    case destinationAlreadyExists(String)
    case privilegeExecutionUnavailable(String)
    case commandFailed(String)
    case fileVerificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedInput: return "不支持的插件文件类型"
        case .invalidMachO: return "所选 dylib 不是有效的 Mach-O 文件"
        case .invalidFilterPlist: return "plist 不包含有效的 Filter 配置"
        case .missingDylibPair: return "未找到与 plist 同名的 dylib"
        case .invalidDeb: return "DEB 文件不符合 ar/Debian 包格式"
        case .targetBundleIdentifierMissing: return "缺少目标应用 Bundle ID"
        case .injectionDirectoryUnavailable: return "未找到当前越狱环境实际使用的 ElleKit TweakInject 目录"
        case let .destinationAlreadyExists(path): return "目标文件已存在，为避免覆盖其他管理器或 DPKG 所有文件，已停止部署：\(path)"
        case let .privilegeExecutionUnavailable(reason): return "无法取得执行权限：\(reason)"
        case let .commandFailed(reason): return "执行失败：\(reason)"
        case let .fileVerificationFailed(path): return "部署后文件验证失败：\(path)"
        }
    }
}
