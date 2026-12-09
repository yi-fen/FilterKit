import Foundation

/// DPKG metadata comes from the live dpkg status database and its package .list file.
public struct DPKGPackageMetadata: Sendable, Equatable, Codable {
    public let identifier: String
    public let name: String?
    public let version: String?
    public let author: String?
    public let architecture: String?

    public init(identifier: String, name: String? = nil, version: String? = nil,
                author: String? = nil, architecture: String? = nil) {
        self.identifier = identifier
        self.name = name
        self.version = version
        self.author = author
        self.architecture = architecture
    }
}

/// Operational management route. DPKG ownership is proven by package .list;
/// everything else is handled as a direct-file plugin and requires explicit confirmation.
public enum PluginOwnership: String, Sendable, Equatable, Codable {
    case filterKit
    case dpkg
}

public struct PluginInventoryItem: Identifiable, Sendable, Equatable {
    public let identifier: String
    public let displayName: String
    public let dylibURL: URL
    public let plistURL: URL
    public let version: String?
    public let author: String?
    public let ownership: PluginOwnership
    public let dpkgPackage: DPKGPackageMetadata?

    public var id: String { identifier }
    public var isFilterKitManaged: Bool { ownership == .filterKit }
    public var fileReference: PluginFileReference {
        PluginFileReference(identifier: identifier, dylibURL: dylibURL,
                            plistURL: plistURL, isFilterKitManaged: isFilterKitManaged)
    }

    public init(identifier: String, displayName: String, dylibURL: URL, plistURL: URL,
                version: String? = nil, author: String? = nil,
                ownership: PluginOwnership, dpkgPackage: DPKGPackageMetadata? = nil) {
        self.identifier = identifier
        self.displayName = displayName
        self.dylibURL = dylibURL
        self.plistURL = plistURL
        self.version = version
        self.author = author
        self.ownership = ownership
        self.dpkgPackage = dpkgPackage
    }
}

public enum PluginInventoryError: Error, LocalizedError, Sendable {
    case injectionDirectoryUnavailable
    case directoryUnreadable(String)

    public var errorDescription: String? {
        switch self {
        case .injectionDirectoryUnavailable: return "无法确定当前 ElleKit 插件目录。"
        case .directoryUnreadable(let reason): return "无法读取插件目录：\(reason)"
        }
    }
}
