import Foundation

public protocol PluginImportBatchInspecting: Sendable {
    func inspectBatch(_ requests: [PluginImportRequest]) async throws -> PluginImportBatchInspection
    func executeBatch(_ batch: PluginImportBatchInspection) async -> PluginImportBatchResult
}
