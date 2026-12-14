import Foundation

public struct DiscoveredApplication: Codable, Equatable, Sendable, Identifiable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public let displayName: String
    public let bundleURL: URL
    public let version: String?
    public let shortVersion: String?
    public let isSystemApplication: Bool
    public let source: ApplicationDiscoverySource
    public let isJailbreakApplication: Bool

    public init(bundleIdentifier: String, displayName: String, bundleURL: URL,
                version: String? = nil, shortVersion: String? = nil,
                isSystemApplication: Bool, source: ApplicationDiscoverySource = .filesystem,
                isJailbreakApplication: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.bundleURL = bundleURL
        self.version = version
        self.shortVersion = shortVersion
        self.isSystemApplication = isSystemApplication
        self.source = source
        self.isJailbreakApplication = isJailbreakApplication
    }
}

public enum ApplicationDiscoverySource: String, Codable, Sendable { case filesystem, launchServices }

public struct ApplicationSearchRoot: Sendable, Equatable {
    public enum Layout: Sendable, Equatable { case flatApplications, applicationContainers }
    public let url: URL
    public let layout: Layout
    public let isSystem: Bool
    public let isJailbreak: Bool
    public let isRequired: Bool
    public init(path: String, layout: Layout, isSystem: Bool, isJailbreak: Bool = false, isRequired: Bool = true) {
        self.url = URL(fileURLWithPath: path, isDirectory: true)
        self.layout = layout; self.isSystem = isSystem; self.isJailbreak = isJailbreak; self.isRequired = isRequired
    }
}

public enum PluginComponentKind: String, Codable, Sendable {
    case dynamicLibrary, filterPlist, framework, bundle, executable, resource, other
}

public enum PluginComponentPresence: String, Codable, Sendable { case present, missing, unknown }

public struct PluginComponent: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let kind: PluginComponentKind
    public let fileName: String
    public let presence: PluginComponentPresence
    public var isInjectionLibrary: Bool {
        guard kind == .dynamicLibrary else { return false }
        let lower = path.lowercased()
        return lower.contains("/usr/lib/tweakinject/") || lower.contains("/library/mobilesubstrate/dynamiclibraries/")
    }
    public init(path: String, kind: PluginComponentKind, presence: PluginComponentPresence = .unknown) {
        self.path = path
        self.kind = kind
        self.fileName = URL(fileURLWithPath: path).lastPathComponent
        self.presence = presence
    }
    private enum CodingKeys: String, CodingKey { case path, kind, fileName, presence }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        kind = try c.decode(PluginComponentKind.self, forKey: .kind)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? URL(fileURLWithPath: path).lastPathComponent
        presence = try c.decodeIfPresent(PluginComponentPresence.self, forKey: .presence) ?? .unknown
    }
}

/// One installed Debian package is the inventory identity. Dylibs/Plists are components,
/// never independent package records unless dpkg reports them as separate packages.
public struct DiscoveredPluginPackage: Codable, Equatable, Sendable, Identifiable {
    public var id: String { packageIdentifier }
    public let packageIdentifier: String
    public let name: String
    public let version: String
    public let architecture: String?
    public let maintainer: String?
    public let description: String?
    public let status: String
    public let components: [PluginComponent]
    public let isInjectionCandidate: Bool
    public let databaseRoot: String

    public init(packageIdentifier: String, name: String, version: String,
                architecture: String? = nil, maintainer: String? = nil,
                description: String? = nil, status: String,
                components: [PluginComponent], isInjectionCandidate: Bool,
                databaseRoot: String) {
        self.packageIdentifier = packageIdentifier
        self.name = name
        self.version = version
        self.architecture = architecture
        self.maintainer = maintainer
        self.description = description
        self.status = status
        self.components = components
        self.isInjectionCandidate = isInjectionCandidate
        self.databaseRoot = databaseRoot
    }
}


public enum PluginOwnership: String, Codable, Sendable { case dpkg, unmanaged, unknown }

public struct DiscoveredStandalonePlugin: Codable, Equatable, Sendable, Identifiable {
    public var id: String { dylibPath }
    public let displayName: String
    public let dylibPath: String
    public let plistPath: String?
    public let version: String?
    public let author: String?
    public let ownership: PluginOwnership
    public init(displayName: String, dylibPath: String, plistPath: String?, version: String?, author: String?, ownership: PluginOwnership) {
        self.displayName = displayName; self.dylibPath = dylibPath; self.plistPath = plistPath
        self.version = version; self.author = author; self.ownership = ownership
    }
}

public struct InventoryScanReport: Codable, Equatable, Sendable {
    public let applications: [DiscoveredApplication]
    public let packages: [DiscoveredPluginPackage]
    public let standalonePlugins: [DiscoveredStandalonePlugin]
    public let warnings: [String]
    public let scannedRoots: [String]
    public let applicationScanComplete: Bool
    public let packageScanComplete: Bool
    public let injectionScanComplete: Bool
    public init(applications: [DiscoveredApplication], packages: [DiscoveredPluginPackage], standalonePlugins: [DiscoveredStandalonePlugin] = [],
                warnings: [String], scannedRoots: [String], applicationScanComplete: Bool = false, packageScanComplete: Bool = false, injectionScanComplete: Bool = false) {
        self.applications = applications
        self.packages = packages
        self.standalonePlugins = standalonePlugins
        self.warnings = warnings
        self.scannedRoots = scannedRoots
        self.applicationScanComplete = applicationScanComplete
        self.packageScanComplete = packageScanComplete
        self.injectionScanComplete = injectionScanComplete
    }
}
