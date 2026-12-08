import Foundation

public struct PluginImportBatchInspection: Sendable, Equatable {
    public let targetBundleIdentifier: String
    public let inspections: [PluginImportInspection]
    public init(targetBundleIdentifier: String, inspections: [PluginImportInspection]) {
        self.targetBundleIdentifier = targetBundleIdentifier
        self.inspections = inspections
    }
}

public enum PluginImportBatchStatus: String, Sendable, Equatable { case succeeded, partiallySucceeded, failed }
public struct PluginImportBatchResult: Sendable, Equatable {
    public let status: PluginImportBatchStatus
    public let succeededCount: Int
    public let failedCount: Int
    public let results: [InjectionOperationResult]
    public init(results: [InjectionOperationResult]) {
        self.results = results
        self.succeededCount = results.filter { $0.status == .deployed || $0.status == .delegatedToPackageManager }.count
        self.failedCount = results.count - succeededCount
        self.status = failedCount == 0 ? .succeeded : (succeededCount == 0 ? .failed : .partiallySucceeded)
    }
}
