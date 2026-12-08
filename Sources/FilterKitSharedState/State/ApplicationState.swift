import Foundation
import FilterKitCore

public struct ApplicationState: Sendable {
    public internal(set) var applications: [ApplicationDescriptor] = []
    public internal(set) var isLoading = false
    public internal(set) var lastScannedAt: Date?
    public internal(set) var lastError: String?
    public internal(set) var scanDiagnostics: ApplicationScanDiagnostics?
    public internal(set) var searchText = ""
    public internal(set) var includesSystemApplications = false

    public var visibleApplications: [ApplicationDescriptor] {
        ApplicationInventoryQuery.filterPreservingInventoryOrder(
            applications, searchText: searchText,
            filter: includesSystemApplications ? .includeSystem : .userOnly)
    }

    public init() {}
}
