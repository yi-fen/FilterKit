import Foundation

public enum ApplicationKind: String, Codable, Sendable {
    case user
    case system
    case unknown
}

public struct ApplicationDescriptor: Identifiable, Codable, Hashable, Sendable {
    public let bundleIdentifier: String
    public let displayName: String
    public let bundleURL: URL
    public let kind: ApplicationKind
    /// LaunchServices metadata; optional so a missing private selector never hides an app.
    public let applicationType: String?
    public let teamIdentifier: String?
    public let shortVersion: String?

    public var id: String { bundleIdentifier }

    public init(bundleIdentifier: String, displayName: String, bundleURL: URL,
                kind: ApplicationKind, applicationType: String? = nil,
                teamIdentifier: String? = nil, shortVersion: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        let normalizedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = normalizedName.isEmpty ? bundleIdentifier : normalizedName
        self.bundleURL = bundleURL
        self.kind = kind
        self.applicationType = applicationType
        self.teamIdentifier = teamIdentifier
        self.shortVersion = shortVersion
    }
}

public struct ApplicationScanResult: Sendable {
    public let applications: [ApplicationDescriptor]
    /// Time from LaunchServices request start until the minimal inventory is ready to publish.
    public let initialInventoryDurationMilliseconds: Double
    /// Total time including optional metadata enrichment.
    public let durationMilliseconds: Double
    public let rawCount: Int
    public init(applications: [ApplicationDescriptor], durationMilliseconds: Double,
                rawCount: Int, initialInventoryDurationMilliseconds: Double = 0) {
        self.applications = applications
        self.initialInventoryDurationMilliseconds = initialInventoryDurationMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.rawCount = rawCount
    }
}

public enum ApplicationClassification {
    /// Mirrors TrollFools' use of LaunchServices applicationType for User/System
    /// classification, while retaining a path fallback when that optional field is absent.
    public static func classify(applicationType: String?, bundleURL: URL) -> ApplicationKind {
        if let applicationType, !applicationType.isEmpty {
            return applicationType == "User" ? .user : .system
        }
        let path = bundleURL.standardizedFileURL.path
        let systemRoots = [
            "/System/Applications/", "/System/Library/CoreServices/",
            "/System/Library/PrivateFrameworks/", "/Applications/"
        ]
        if systemRoots.contains(where: path.hasPrefix) { return .system }

        let userRoots = [
            "/var/containers/Bundle/Application/",
            "/private/var/containers/Bundle/Application/",
            "/var/mobile/Containers/Bundle/Application/",
            "/private/var/mobile/Containers/Bundle/Application/"
        ]
        if userRoots.contains(where: path.hasPrefix) { return .user }
        return .unknown
    }

    public static func classify(bundleURL: URL) -> ApplicationKind {
        classify(applicationType: nil, bundleURL: bundleURL)
    }
}
