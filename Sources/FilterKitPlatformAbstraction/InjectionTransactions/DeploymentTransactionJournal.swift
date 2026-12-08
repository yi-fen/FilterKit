import Foundation

public enum DeploymentTransactionState: String, Codable, Sendable, CaseIterable {
    case planned
    case prepared
    case committing
    case committed
    case rollingBack
    case rolledBack
    case recoveryRequired
}

/// Durable metadata only. Payload bytes are deliberately kept in staged files, never journaled.
public struct DeploymentTransactionRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let pluginIdentifier: String
    public let targetBundleIdentifier: String
    public let sourceDylibPath: String
    public let destinationDylibPath: String
    public let destinationPlistPath: String
    public let createdAt: Date
    public var updatedAt: Date
    public var state: DeploymentTransactionState
    public var detail: String?

    public init(id: UUID = UUID(), pluginIdentifier: String, targetBundleIdentifier: String,
                sourceDylibPath: String, destinationDylibPath: String, destinationPlistPath: String,
                createdAt: Date = Date(), updatedAt: Date = Date(), state: DeploymentTransactionState = .planned,
                detail: String? = nil) {
        self.id = id
        self.pluginIdentifier = pluginIdentifier
        self.targetBundleIdentifier = targetBundleIdentifier
        self.sourceDylibPath = sourceDylibPath
        self.destinationDylibPath = destinationDylibPath
        self.destinationPlistPath = destinationPlistPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.state = state
        self.detail = detail
    }
}

public protocol DeploymentTransactionJournal: Sendable {
    func upsert(_ record: DeploymentTransactionRecord) async throws
    func record(id: UUID) async throws -> DeploymentTransactionRecord?
    func unfinishedRecords() async throws -> [DeploymentTransactionRecord]
}

public enum DeploymentTransactionError: Error, Sendable, Equatable {
    case invalidPlan
    case prepareFailed(String)
    case commitFailed(String)
    case verificationFailed(String)
    case rollbackFailed(String)
}

/// Privileged implementation owns the actual filesystem operations and must be idempotent by transaction ID.
/// Implementations must never overwrite files not owned by FilterKit or by the same transaction.
public protocol PluginPairDeploymentBackend: Sendable {
    func makeRecord(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> DeploymentTransactionRecord
    func prepare(record: DeploymentTransactionRecord, filterData: Data) async throws
    func commit(record: DeploymentTransactionRecord) async throws
    func verify(record: DeploymentTransactionRecord) async throws
    func rollback(record: DeploymentTransactionRecord) async throws
    /// Releases transaction staging only after a terminal Journal state is durable.
    func finalize(record: DeploymentTransactionRecord) async
}

public extension PluginPairDeploymentBackend {
    func finalize(record: DeploymentTransactionRecord) async {}
}
