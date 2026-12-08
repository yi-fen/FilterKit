import Foundation
import FilterKitPlatformAbstraction

/// Fail-closed decorator for a real privileged deployment backend.
/// It does not implement privilege escalation or filesystem writes; it prevents a backend
/// from being entered unless the current runtime evidence authorizes complete file transactions.
public struct CapabilityGatedPluginPairDeploymentBackend: PluginPairDeploymentBackend {
    private let base: any PluginPairDeploymentBackend
    private let capabilityProvider: any DeploymentCapabilityProviding

    public init(base: any PluginPairDeploymentBackend,
                capabilityProvider: any DeploymentCapabilityProviding) {
        self.base = base
        self.capabilityProvider = capabilityProvider
    }

    public func makeRecord(dylib: URL, filterData: Data,
                           targetBundleIdentifier: String) async throws -> DeploymentTransactionRecord {
        try await requireDeploymentCapability()
        return try await base.makeRecord(dylib: dylib, filterData: filterData,
                                         targetBundleIdentifier: targetBundleIdentifier)
    }

    public func prepare(record: DeploymentTransactionRecord, filterData: Data) async throws {
        try await requireDeploymentCapability()
        try await base.prepare(record: record, filterData: filterData)
    }

    public func commit(record: DeploymentTransactionRecord) async throws {
        try await requireDeploymentCapability()
        try await base.commit(record: record)
    }

    public func verify(record: DeploymentTransactionRecord) async throws {
        try await requireDeploymentCapability()
        try await base.verify(record: record)
    }

    /// Rollback deliberately bypasses the forward-operation gate: cleanup must remain possible
    /// after capability loss. The underlying backend must still authenticate its executor and
    /// enforce transaction ownership before changing any file.
    public func rollback(record: DeploymentTransactionRecord) async throws {
        try await base.rollback(record: record)
    }

    private func requireDeploymentCapability() async throws {
        let capability = await capabilityProvider.deploymentCapability()
        guard capability.canPerformFileTransaction else {
            throw DeploymentAuthorizationError.privilegedFileTransactionUnavailable(capability.evidence)
        }
    }
}
