import Foundation

public struct InstalledApplication: Identifiable, Codable, Equatable, Sendable {
    public var id: String { bundleIdentifier }
    public let bundleIdentifier: String
    public var displayName: String
    public var bundleURL: String?
    public var version: String?
    public var shortVersion: String?
    public var isSystemApplication: Bool
    public var isDiscovered: Bool
    public var isManuallyManaged: Bool
    public var isJailbreakApplication: Bool

    public init(bundleIdentifier: String, displayName: String, bundleURL: String? = nil,
                version: String? = nil, shortVersion: String? = nil,
                isSystemApplication: Bool = false, isDiscovered: Bool = false, isManuallyManaged: Bool = true, isJailbreakApplication: Bool = false) {
        self.bundleIdentifier = bundleIdentifier; self.displayName = displayName
        self.bundleURL = bundleURL; self.version = version; self.shortVersion = shortVersion
        self.isSystemApplication = isSystemApplication; self.isDiscovered = isDiscovered
        self.isManuallyManaged = isManuallyManaged; self.isJailbreakApplication = isJailbreakApplication
    }

    private enum CodingKeys: String, CodingKey {
        case bundleIdentifier, displayName, bundleURL, version, shortVersion, isSystemApplication, isDiscovered, isManuallyManaged, isJailbreakApplication
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bundleIdentifier = try c.decode(String.self, forKey: .bundleIdentifier)
        displayName = try c.decode(String.self, forKey: .displayName)
        bundleURL = try c.decodeIfPresent(String.self, forKey: .bundleURL)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        shortVersion = try c.decodeIfPresent(String.self, forKey: .shortVersion)
        isSystemApplication = try c.decodeIfPresent(Bool.self, forKey: .isSystemApplication) ?? false
        isDiscovered = try c.decodeIfPresent(Bool.self, forKey: .isDiscovered) ?? false
        isManuallyManaged = try c.decodeIfPresent(Bool.self, forKey: .isManuallyManaged) ?? true
        isJailbreakApplication = try c.decodeIfPresent(Bool.self, forKey: .isJailbreakApplication) ?? false
    }
}
