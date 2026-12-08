import FilterKitCore

public protocol ApplicationDiscoveryProviding: Sendable {
    var providerIdentifier: String { get }
    func discoverApplications() async throws -> ApplicationDiscoveryResult
}

public enum ApplicationDiscoveryError: Error, Equatable, Sendable {
    case unsupportedPlatform
    case serviceUnavailable
    case invalidResponse
}
