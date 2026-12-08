import Foundation

public enum ApplicationKind: String, Codable, Sendable { case user, system, unknown }

/// Records why a classification was assigned; unknown is intentional when evidence is insufficient.
public enum ApplicationClassificationEvidence: String, Codable, Sendable {
    case systemApplicationsDirectory
    case userApplicationContainer
    case insufficientPathEvidence
}

public enum ApplicationDiscoverySource: String, Codable, Sendable {
    case launchServices
    case fixture
    case unavailable
}

public struct ApplicationDescriptor: Identifiable, Hashable, Codable, Sendable {
    public let bundleIdentifier: String
    public let displayName: String
    public let bundleURL: URL?
    public let kind: ApplicationKind
    public let classificationEvidence: ApplicationClassificationEvidence
    public let shortVersion: String?
    public let buildVersion: String?
    public let executableName: String?
    public let discoverySource: ApplicationDiscoverySource

    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, displayName: String, bundleURL: URL?, kind: ApplicationKind = .unknown,
                classificationEvidence: ApplicationClassificationEvidence = .insufficientPathEvidence,
                shortVersion: String? = nil, buildVersion: String? = nil, executableName: String? = nil,
                discoverySource: ApplicationDiscoverySource = .fixture) {
        self.bundleIdentifier = bundleIdentifier
        let normalizedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = normalizedName.isEmpty ? bundleIdentifier : normalizedName
        self.bundleURL = bundleURL
        self.kind = kind
        self.classificationEvidence = classificationEvidence
        self.shortVersion = shortVersion
        self.buildVersion = buildVersion
        self.executableName = executableName
        self.discoverySource = discoverySource
    }
}

public struct ApplicationFieldReadCounts: Sendable, Equatable {
    public let identifier: Int
    public let bundleURL: Int
    public let localizedName: Int
    public let shortVersion: Int
    public let buildVersion: Int
    public let executableName: Int

    public init(identifier: Int = 0, bundleURL: Int = 0, localizedName: Int = 0,
                shortVersion: Int = 0, buildVersion: Int = 0, executableName: Int = 0) {
        self.identifier = identifier; self.bundleURL = bundleURL; self.localizedName = localizedName
        self.shortVersion = shortVersion; self.buildVersion = buildVersion; self.executableName = executableName
    }
}

public struct ApplicationScanDiagnostics: Sendable, Equatable {
    public let rawProxyCount: Int
    public let acceptedCount: Int
    public let rejectedMissingIdentifier: Int
    public let rejectedMissingBundleURL: Int
    public let plistFallbackCount: Int
    public let fieldReads: ApplicationFieldReadCounts
    public let durationMilliseconds: Double

    public init(rawProxyCount: Int = 0, acceptedCount: Int = 0, rejectedMissingIdentifier: Int = 0,
                rejectedMissingBundleURL: Int = 0, plistFallbackCount: Int = 0,
                fieldReads: ApplicationFieldReadCounts = .init(), durationMilliseconds: Double = 0) {
        self.rawProxyCount = rawProxyCount; self.acceptedCount = acceptedCount
        self.rejectedMissingIdentifier = rejectedMissingIdentifier; self.rejectedMissingBundleURL = rejectedMissingBundleURL
        self.plistFallbackCount = plistFallbackCount; self.fieldReads = fieldReads
        self.durationMilliseconds = max(0, durationMilliseconds)
    }

    public var identifierSuccessRate: Double { successRate(fieldReads.identifier) }
    public var bundleURLSuccessRate: Double { successRate(fieldReads.bundleURL) }
    public var localizedNameSuccessRate: Double { successRate(fieldReads.localizedName) }
    public var shortVersionSuccessRate: Double { successRate(fieldReads.shortVersion) }
    public var buildVersionSuccessRate: Double { successRate(fieldReads.buildVersion) }
    public var executableNameSuccessRate: Double { successRate(fieldReads.executableName) }

    public func successRate(_ successfulReads: Int) -> Double {
        guard rawProxyCount > 0 else { return 0 }
        return min(1, Double(successfulReads) / Double(rawProxyCount))
    }
}

public struct ApplicationDiscoveryResult: Sendable, Equatable {
    public let applications: [ApplicationDescriptor]
    public let diagnostics: ApplicationScanDiagnostics
    public init(applications: [ApplicationDescriptor], diagnostics: ApplicationScanDiagnostics) {
        self.applications = applications; self.diagnostics = diagnostics
    }
}

public struct ApplicationSnapshot: Sendable, Equatable {
    public let applications: [ApplicationDescriptor]
    public let scannedAt: Date
    public let source: String
    public let diagnostics: ApplicationScanDiagnostics

    public init(applications: [ApplicationDescriptor], scannedAt: Date = .now, source: String,
                diagnostics: ApplicationScanDiagnostics = .init()) {
        self.applications = applications; self.scannedAt = scannedAt; self.source = source
        self.diagnostics = diagnostics
    }
}

public enum ApplicationInventoryFilter: String, Sendable, CaseIterable { case userOnly, includeSystem }

public enum ApplicationInventoryQuery {
    /// Filters an already canonical (deduplicated and sorted) inventory without sorting
    /// it again. The application cache establishes the stable order once per scan.
    public static func filterPreservingInventoryOrder(
        _ applications: [ApplicationDescriptor], searchText: String = "",
        filter: ApplicationInventoryFilter = .userOnly
    ) -> [ApplicationDescriptor] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return applications.filter { application in
            guard filter == .includeSystem || application.kind != .system else { return false }
            guard !query.isEmpty else { return true }
            return application.displayName.localizedStandardContains(query)
                || application.bundleIdentifier.localizedStandardContains(query)
        }
    }

    public static func filter(_ applications: [ApplicationDescriptor], searchText: String = "",
                              filter: ApplicationInventoryFilter = .userOnly) -> [ApplicationDescriptor] {
        let visible = applications.filter { filter == .includeSystem || $0.kind != .system }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = query.isEmpty ? visible : visible.filter {
            $0.displayName.localizedStandardContains(query) || $0.bundleIdentifier.localizedStandardContains(query)
        }
        return matched.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.bundleIdentifier < $1.bundleIdentifier : order == .orderedAscending
        }
    }
}
