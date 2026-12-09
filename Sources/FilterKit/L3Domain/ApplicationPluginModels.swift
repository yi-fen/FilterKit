import Foundation

public enum PluginAssociationKind: String, Codable, Sendable {
    /// The Bundle ID is present in the plugin's original Filter.Bundles rule.
    case exclusive
    /// The Bundle ID was added through FilterKit's plugin-detail association editor.
    case extended
    /// Both the original rule and FilterKit's extension record include this Bundle ID.
    case exclusiveAndExtended
}

public struct PluginFileReference: Identifiable, Sendable, Equatable {
    public let identifier: String
    public let dylibURL: URL
    public let plistURL: URL
    public let isFilterKitManaged: Bool

    public var id: String { identifier }

    public init(identifier: String, dylibURL: URL, plistURL: URL, isFilterKitManaged: Bool) {
        self.identifier = identifier
        self.dylibURL = dylibURL
        self.plistURL = plistURL
        self.isFilterKitManaged = isFilterKitManaged
    }
}

public struct ApplicationPluginDescriptor: Identifiable, Sendable, Equatable {
    public let identifier: String
    public let dylibURL: URL
    public let plistURL: URL
    public let isEnabledForApplication: Bool
    public let isFilterKitManaged: Bool
    public let associationKind: PluginAssociationKind
    public let displayName: String
    public let version: String?
    public let author: String?
    public let fileSize: Int64
    public let informationStatus: PluginInformationStatus
    public let ownership: PluginOwnership
    public let dpkgPackage: DPKGPackageMetadata?

    public var id: String { identifier }
    public var fileReference: PluginFileReference {
        PluginFileReference(identifier: identifier, dylibURL: dylibURL, plistURL: plistURL,
                           isFilterKitManaged: isFilterKitManaged)
    }

    public init(identifier: String, dylibURL: URL, plistURL: URL,
                isEnabledForApplication: Bool, isFilterKitManaged: Bool,
                associationKind: PluginAssociationKind = .exclusive,
                displayName: String? = nil, version: String? = nil, author: String? = nil,
                fileSize: Int64 = 0, informationStatus: PluginInformationStatus = .complete,
                ownership: PluginOwnership? = nil, dpkgPackage: DPKGPackageMetadata? = nil) {
        self.identifier = identifier
        self.dylibURL = dylibURL
        self.plistURL = plistURL
        self.isEnabledForApplication = isEnabledForApplication
        self.isFilterKitManaged = isFilterKitManaged
        self.associationKind = associationKind
        self.displayName = displayName ?? identifier
        self.version = version
        self.author = author
        self.fileSize = fileSize
        self.informationStatus = informationStatus
        self.ownership = ownership ?? (isFilterKitManaged ? .filterKit : .externalOrUnknown)
        self.dpkgPackage = dpkgPackage
    }
}

public struct PluginAssociationSnapshot: Sendable, Equatable {
    public let exclusiveBundleIdentifiers: [String]
    public let extendedBundleIdentifiers: [String]

    public var allBundleIdentifiers: [String] {
        var result = exclusiveBundleIdentifiers
        for identifier in extendedBundleIdentifiers where !result.contains(identifier) {
            result.append(identifier)
        }
        return result
    }

    public init(exclusiveBundleIdentifiers: [String], extendedBundleIdentifiers: [String]) {
        self.exclusiveBundleIdentifiers = exclusiveBundleIdentifiers
        self.extendedBundleIdentifiers = extendedBundleIdentifiers
    }
}

public enum ApplicationPluginControlError: Error, LocalizedError, Equatable {
    case notFilterKitManaged
    case unsupportedFilter
    case pluginFilesMissing
    case invalidFilter
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFilterKitManaged: return "该插件不归 FilterKit 管理，为避免破坏 DPKG 或第三方文件，不能修改它的关联或应用级开关。"
        case .unsupportedFilter: return "该插件没有明确的 Filter.Bundles 规则，无法安全管理应用关联。"
        case .pluginFilesMissing: return "插件文件已不存在，请刷新插件详情。"
        case .invalidFilter: return "插件 plist 的 Filter 配置无效。"
        case .writeFailed(let reason): return "写入插件关联配置失败：\(reason)"
        }
    }
}
