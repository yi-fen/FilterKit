import Foundation

/// A package repository configured by the user. This model does not imply trust or auto-installation.
public struct PluginSource: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var baseURL: URL
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, baseURL: URL, isEnabled: Bool = true) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL
        self.isEnabled = isEnabled
    }
}
