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

/// Presentation grouping only: one DPKG Package Identifier is one Plugins-list row,
/// while its individual dylib components remain independent for association and toggles.
public struct PluginInventoryListEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let version: String?
    public let author: String?
    public let dpkgPackage: DPKGPackageMetadata?
    public let components: [PluginInventoryItem]

    public var isDPKGPackage: Bool { dpkgPackage != nil }

    public init(dpkgPackage: DPKGPackageMetadata, components: [PluginInventoryItem]) {
        self.id = "dpkg:\(dpkgPackage.identifier)"
        self.displayName = dpkgPackage.name ?? components.first?.displayName ?? dpkgPackage.identifier
        self.version = dpkgPackage.version ?? components.first?.version
        self.author = dpkgPackage.author ?? components.first?.author
        self.dpkgPackage = dpkgPackage
        self.components = components.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public init(plugin: PluginInventoryItem) {
        self.id = "plugin:\(plugin.identifier)"
        self.displayName = plugin.displayName
        self.version = plugin.version
        self.author = plugin.author
        self.dpkgPackage = nil
        self.components = [plugin]
    }

    /// DPKG identity is strictly Package Identifier. Matching display names/authors
    /// never merge distinct Debian packages.
    public static func makeEntries(from plugins: [PluginInventoryItem]) -> [PluginInventoryListEntry] {
        var packageComponents: [String: [PluginInventoryItem]] = [:]
        var packageMetadata: [String: DPKGPackageMetadata] = [:]
        var standalone: [PluginInventoryItem] = []

        for plugin in plugins {
            if plugin.ownership == .dpkg, let package = plugin.dpkgPackage {
                packageComponents[package.identifier, default: []].append(plugin)
                packageMetadata[package.identifier] = package
            } else {
                standalone.append(plugin)
            }
        }

        var entries = standalone.map(PluginInventoryListEntry.init(plugin:))
        for identifier in packageComponents.keys.sorted() {
            guard let package = packageMetadata[identifier],
                  let components = packageComponents[identifier] else { continue }
            entries.append(PluginInventoryListEntry(dpkgPackage: package, components: components))
        }
        return entries.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
