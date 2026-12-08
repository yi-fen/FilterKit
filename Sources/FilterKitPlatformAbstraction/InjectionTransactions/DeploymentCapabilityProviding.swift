import Foundation

/// Runtime, evidence-backed authorization for privileged deployment operations.
/// Implementations must derive this value from current device evidence, never static configuration.
public protocol DeploymentCapabilityProviding: Sendable {
    func deploymentCapability() async -> PrivilegeCapability
}

public enum DeploymentAuthorizationError: Error, Sendable, Equatable {
    case privilegedFileTransactionUnavailable(String)
}
