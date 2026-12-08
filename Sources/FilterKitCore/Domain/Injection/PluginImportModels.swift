import Foundation

public enum PluginImportKind: String, Sendable, Equatable { case dylib, filterPlist, zip, deb }
public enum PluginImportDisposition: String, Sendable, Equatable { case manualInjection, packageManagerInstall, unsupported }
public enum InjectionReadiness: String, Sendable, Equatable { case readyForDeployment, blocked, packageManagerRequired }

public struct PluginImportRequest: Sendable, Equatable {
    public let fileURL: URL
    public let targetBundleIdentifier: String
    public init(fileURL: URL, targetBundleIdentifier: String) {
        self.fileURL = fileURL
        self.targetBundleIdentifier = targetBundleIdentifier
    }
}

public struct PluginImportInspection: Sendable, Equatable {
    public let kind: PluginImportKind
    public let sourceURL: URL
    public let disposition: PluginImportDisposition
    public let pluginIdentifier: String
    public let dylibURL: URL?
    public let filterURL: URL?
    public let generatedFilterData: Data?
    public let readiness: InjectionReadiness
    public let message: String
    public init(kind: PluginImportKind, sourceURL: URL, disposition: PluginImportDisposition, pluginIdentifier: String,
                dylibURL: URL? = nil, filterURL: URL? = nil, generatedFilterData: Data? = nil,
                readiness: InjectionReadiness, message: String) {
        self.kind = kind; self.sourceURL = sourceURL; self.disposition = disposition; self.pluginIdentifier = pluginIdentifier
        self.dylibURL = dylibURL; self.filterURL = filterURL; self.generatedFilterData = generatedFilterData
        self.readiness = readiness; self.message = message
    }
}

public enum InjectionOperationStatus: String, Sendable, Equatable { case inspected, blocked, delegatedToPackageManager, deployed }
public struct InjectionOperationResult: Sendable, Equatable {
    public let status: InjectionOperationStatus
    public let message: String
    public let pluginIdentifier: String?
    public init(status: InjectionOperationStatus, message: String, pluginIdentifier: String? = nil) {
        self.status = status; self.message = message; self.pluginIdentifier = pluginIdentifier
    }
}

public enum PluginImportError: Error, Sendable, Equatable {
    case targetBundleIdentifierMissing
    case unsupportedFileType
    case unreadableFile
    case invalidMachO
    case invalidDebArchive
    case invalidFilterPlist(String)
    case importServiceUnavailable
    case packageManagerUnavailable
}
