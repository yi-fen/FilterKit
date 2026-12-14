import Foundation

public enum RelationOrigin: String, Codable, Sendable { case originalPlist, extended }

public struct PluginApplicationRelation: Codable, Hashable, Sendable {
    public let pluginID: UUID
    public let bundleIdentifier: String
    public let origin: RelationOrigin

    public init(pluginID: UUID, bundleIdentifier: String, origin: RelationOrigin) {
        self.pluginID = pluginID
        self.bundleIdentifier = bundleIdentifier.lowercased()
        self.origin = origin
    }
}

/// User-controlled switch for one concrete plugin ↔ APP relation.
/// This is the APP-page switch; it is distinct from Plugin.isGloballyEnabled.
public struct PluginApplicationControl: Codable, Hashable, Identifiable, Sendable {
    public var id: String { Self.key(pluginID: pluginID, bundleIdentifier: bundleIdentifier) }
    public let pluginID: UUID
    public let bundleIdentifier: String
    public var isEnabled: Bool

    public init(pluginID: UUID, bundleIdentifier: String, isEnabled: Bool = true) {
        self.pluginID = pluginID
        self.bundleIdentifier = bundleIdentifier.lowercased()
        self.isEnabled = isEnabled
    }

    public static func key(pluginID: UUID, bundleIdentifier: String) -> String {
        "\(pluginID.uuidString.lowercased())::\(bundleIdentifier.lowercased())"
    }
}
