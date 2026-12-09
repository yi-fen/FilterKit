import Foundation

/// Describes whether the on-disk injection metadata can be used as-is.
/// This is deliberately independent from the installation backend and file ownership.
public enum PluginInformationStatus: String, Sendable, Equatable, Codable {
    case complete
    case autoCompletable
    case invalid
    case missingDylib
    case unknown
}

/// File ownership is not inferred merely from the absence of a FilterKit registry entry.
public struct DPKGPackageMetadata: Sendable, Equatable, Codable {
    public let identifier: String
    public let name: String?
    public let version: String?
    public let architecture: String?

    public init(identifier: String, name: String? = nil, version: String? = nil,
                architecture: String? = nil) {
        self.identifier = identifier
        self.name = name
        self.version = version
        self.architecture = architecture
    }
}

public enum PluginOwnership: String, Sendable, Equatable, Codable {
    case filterKit
    case dpkg
    case externalOrUnknown
}

public enum PluginInstallationBackend: String, Sendable, Equatable, Codable {
    case native
    // Decode-only compatibility for records written by 0.0.18 and earlier.
    case dpkg
    case unknown
}

/// Durable proof that FilterKit Native deployed this exact pair. It deliberately
/// contains no acquisition-entry, manual-injection, DEB-completeness, or UI status.
/// DPKG ownership is always resolved from the live package database.
public struct PluginInstallationRecord: Sendable, Equatable, Codable {
    public let identifier: String
    public let backend: PluginInstallationBackend
    public let ownership: PluginOwnership
    public let installedPaths: [String]
    public let installedAt: Date

    public init(identifier: String, backend: PluginInstallationBackend = .native,
                ownership: PluginOwnership = .filterKit, installedPaths: [String],
                installedAt: Date = Date()) {
        self.identifier = identifier
        self.backend = backend
        self.ownership = ownership
        self.installedPaths = installedPaths
        self.installedAt = installedAt
    }
}

public struct PluginInventoryItem: Identifiable, Sendable, Equatable {
    public let identifier: String
    public let displayName: String
    public let dylibURL: URL
    public let plistURL: URL
    public let fileSize: Int64
    public let modifiedAt: Date?
    public let version: String?
    public let author: String?
    public let isFilterKitManaged: Bool
    public let informationStatus: PluginInformationStatus
    public let ownership: PluginOwnership
    public let dpkgPackage: DPKGPackageMetadata?

    public var id: String { identifier }

    public var fileReference: PluginFileReference {
        PluginFileReference(identifier: identifier, dylibURL: dylibURL,
                            plistURL: plistURL, isFilterKitManaged: isFilterKitManaged)
    }

    public init(identifier: String, displayName: String, dylibURL: URL, plistURL: URL,
                fileSize: Int64, modifiedAt: Date?, version: String?, author: String?,
                isFilterKitManaged: Bool, informationStatus: PluginInformationStatus = .complete,
                ownership: PluginOwnership? = nil, dpkgPackage: DPKGPackageMetadata? = nil) {
        self.identifier = identifier
        self.displayName = displayName
        self.dylibURL = dylibURL
        self.plistURL = plistURL
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.version = version
        self.author = author
        self.isFilterKitManaged = isFilterKitManaged
        self.informationStatus = informationStatus
        self.ownership = ownership ?? (isFilterKitManaged ? .filterKit : .externalOrUnknown)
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

/// A presentation-level inventory entity. DPKG components are grouped under one
/// package identity; Native and external components remain independent entries.
public struct PluginInventoryGroup: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case dpkgPackage, native, external }
    public let id: String
    public let title: String
    public let kind: Kind
    public let package: DPKGPackageMetadata?
    public let components: [PluginInventoryItem]

    public init(id: String, title: String, kind: Kind, package: DPKGPackageMetadata? = nil, components: [PluginInventoryItem]) {
        self.id = id; self.title = title; self.kind = kind; self.package = package; self.components = components
    }

    public static func grouped(_ items: [PluginInventoryItem]) -> [PluginInventoryGroup] {
        let packageBuckets = Dictionary(grouping: items.filter { $0.ownership == .dpkg && $0.dpkgPackage != nil }) { $0.dpkgPackage!.identifier }
        var result: [PluginInventoryGroup] = packageBuckets.keys.sorted().compactMap { packageID in
            guard let components = packageBuckets[packageID], let package = components.first?.dpkgPackage else { return nil }
            let title = package.name.flatMap { $0.isEmpty ? nil : $0 } ?? packageID
            return PluginInventoryGroup(id: "dpkg:\(packageID)", title: title, kind: .dpkgPackage, package: package,
                components: components.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending })
        }
        for item in items where item.ownership != .dpkg || item.dpkgPackage == nil {
            let kind: Kind = item.ownership == .filterKit && item.dpkgPackage == nil ? .native : .external
            result.append(PluginInventoryGroup(id: "\(kind.rawValue):\(item.identifier)", title: item.displayName, kind: kind, components: [item]))
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
