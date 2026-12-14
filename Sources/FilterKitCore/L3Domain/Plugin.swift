import Foundation

public struct Plugin: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var bundleIdentifier: String?
    /// The only plugin-side runtime switch. Managed on the Plugins page and applies globally.
    public var isGloballyEnabled: Bool
    /// Legacy single-filter payload retained for compatibility with pre-inventory records.
    public var originalFilter: Data?
    /// User-added relations are stored separately and never overwrite the original filter.
    public var extendedBundleIdentifiers: Set<String>
    /// Installed Debian package identity; one package owns all listed components.
    public var inventoryIdentity: String?
    public var ownership: PluginOwnership?
    public var packageIdentifier: String?
    public var packageStatus: String?
    public var packageMaintainer: String?
    public var packageDescription: String?
    public var packageVersion: String?
    public var packageArchitecture: String?
    public var components: [PluginComponent]
    public var originalFilterFiles: [String]
    public var isInventoryManaged: Bool
    public var isInstalled: Bool

    public init(id: UUID = UUID(), name: String, bundleIdentifier: String? = nil,
                isGloballyEnabled: Bool = true, originalFilter: Data? = nil,
                extendedBundleIdentifiers: Set<String> = [], inventoryIdentity: String? = nil, ownership: PluginOwnership? = nil, packageIdentifier: String? = nil, packageStatus: String? = nil,
                packageMaintainer: String? = nil, packageDescription: String? = nil, packageVersion: String? = nil, packageArchitecture: String? = nil,
                components: [PluginComponent] = [], originalFilterFiles: [String] = [], isInventoryManaged: Bool = false, isInstalled: Bool = true) {
        self.id = id; self.name = name; self.bundleIdentifier = bundleIdentifier
        self.isGloballyEnabled = isGloballyEnabled; self.originalFilter = originalFilter
        self.extendedBundleIdentifiers = extendedBundleIdentifiers
        self.inventoryIdentity = inventoryIdentity; self.ownership = ownership
        self.packageIdentifier = packageIdentifier; self.packageStatus = packageStatus
        self.packageMaintainer = packageMaintainer; self.packageDescription = packageDescription
        self.packageVersion = packageVersion
        self.packageArchitecture = packageArchitecture; self.components = components
        self.originalFilterFiles = originalFilterFiles; self.isInventoryManaged = isInventoryManaged
        self.isInstalled = isInstalled
    }

    public var isReadyForInjection: Bool {
        guard isInstalled else { return false }
        guard isInventoryManaged else { return true }
        let hasPresentDylib = components.contains { $0.isInjectionLibrary && $0.presence == .present }
        guard hasPresentDylib else { return false }
        guard packageIdentifier != nil else { return true }
        let tokens = (packageStatus ?? "").split(whereSeparator: \.isWhitespace)
        return tokens.count == 3 && ["install", "hold"].contains(String(tokens[0]))
            && tokens[1] == "ok" && tokens[2] == "installed"
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bundleIdentifier, isGloballyEnabled, originalFilter, extendedBundleIdentifiers
        case inventoryIdentity, ownership, packageIdentifier, packageStatus, packageMaintainer, packageDescription, packageVersion, packageArchitecture, components, originalFilterFiles, isInventoryManaged, isInstalled
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        isGloballyEnabled = try c.decodeIfPresent(Bool.self, forKey: .isGloballyEnabled) ?? true
        originalFilter = try c.decodeIfPresent(Data.self, forKey: .originalFilter)
        extendedBundleIdentifiers = try c.decodeIfPresent(Set<String>.self, forKey: .extendedBundleIdentifiers) ?? []
        inventoryIdentity = try c.decodeIfPresent(String.self, forKey: .inventoryIdentity)
        ownership = try c.decodeIfPresent(PluginOwnership.self, forKey: .ownership)
        packageIdentifier = try c.decodeIfPresent(String.self, forKey: .packageIdentifier)
        packageStatus = try c.decodeIfPresent(String.self, forKey: .packageStatus)
        packageMaintainer = try c.decodeIfPresent(String.self, forKey: .packageMaintainer)
        packageDescription = try c.decodeIfPresent(String.self, forKey: .packageDescription)
        packageVersion = try c.decodeIfPresent(String.self, forKey: .packageVersion)
        packageArchitecture = try c.decodeIfPresent(String.self, forKey: .packageArchitecture)
        components = try c.decodeIfPresent([PluginComponent].self, forKey: .components) ?? []
        originalFilterFiles = try c.decodeIfPresent([String].self, forKey: .originalFilterFiles) ?? []
        isInventoryManaged = try c.decodeIfPresent(Bool.self, forKey: .isInventoryManaged) ?? false
        isInstalled = try c.decodeIfPresent(Bool.self, forKey: .isInstalled) ?? true
    }
}
