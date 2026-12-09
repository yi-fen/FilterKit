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
    public let version: String?

    public init(identifier: String, version: String? = nil) {
        self.identifier = identifier
        self.version = version
    }
}

public enum PluginOwnership: String, Sendable, Equatable, Codable {
    case filterKit
    case dpkg
    case externalOrUnknown
}

/// Where the user supplied the package. This is provenance only; it never decides
/// which backend owns installation or removal.
public enum PluginInstallationSource: String, Sendable, Equatable, Codable {
    case applicationsManual
    case pluginSources
    case unknown
}

public enum PluginInstallationBackend: String, Sendable, Equatable, Codable {
    case native
    case dpkg
    case unknown
}

public enum PluginInstallationRecordState: String, Sendable, Equatable, Codable {
    case complete
    case partial
}

/// Durable receipt of the operation that actually installed the files.
/// Information completeness and ownership are intentionally independent.
public struct PluginInstallationRecord: Sendable, Equatable, Codable {
    public let identifier: String
    public let source: PluginInstallationSource
    public let inputKind: PluginInputKind
    public let informationStatus: PluginInformationStatus
    public let backend: PluginInstallationBackend
    public let ownership: PluginOwnership
    public let recordState: PluginInstallationRecordState
    public let packageIdentifier: String?
    public let packageVersion: String?
    public let installedPaths: [String]
    public let installedAt: Date

    public init(identifier: String, source: PluginInstallationSource, inputKind: PluginInputKind,
                informationStatus: PluginInformationStatus, backend: PluginInstallationBackend,
                ownership: PluginOwnership, recordState: PluginInstallationRecordState = .complete,
                packageIdentifier: String? = nil, packageVersion: String? = nil,
                installedPaths: [String] = [], installedAt: Date = Date()) {
        self.identifier = identifier; self.source = source; self.inputKind = inputKind
        self.informationStatus = informationStatus; self.backend = backend; self.ownership = ownership
        self.recordState = recordState; self.packageIdentifier = packageIdentifier
        self.packageVersion = packageVersion; self.installedPaths = installedPaths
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
