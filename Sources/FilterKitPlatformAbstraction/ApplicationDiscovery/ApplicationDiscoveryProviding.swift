import FilterKitCore

public protocol ApplicationDiscoveryProviding: Sendable {
    var providerIdentifier: String { get }
    func discoverApplications() async throws -> ApplicationDiscoveryResult
}

public enum ApplicationDiscoveryError: Error, Equatable, Sendable {
    case unsupportedPlatform
    case serviceUnavailable
    case invalidResponse
    /// LaunchServices returned no usable application records; this is not a valid inventory snapshot.
    case emptyInventory
}
