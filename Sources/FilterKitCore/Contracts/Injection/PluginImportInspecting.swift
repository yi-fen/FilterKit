import Foundation

public protocol PluginImportInspecting: Sendable {
    func inspect(_ request: PluginImportRequest) async throws -> PluginImportInspection
}
