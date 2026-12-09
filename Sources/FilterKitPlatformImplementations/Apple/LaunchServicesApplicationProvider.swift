import Foundation
import FilterKitCore
import FilterKitPlatformAbstraction

#if canImport(UIKit) && canImport(ObjectiveC)
import UIKit
import ObjectiveC

/// LaunchServices inventory adapter. Private selectors and proxy behavior require device verification.
public struct LaunchServicesApplicationProvider: ApplicationDiscoveryProviding {
    public let providerIdentifier = "apple.launchservices.workspace"
    public init() {}

    public func discoverApplications() async throws -> ApplicationDiscoveryResult {
        // ApplicationCache owns the single background task and coalesces concurrent scans.
        try Self.scan()
    }

    private static func scan() throws -> ApplicationDiscoveryResult {
        let start = DispatchTime.now().uptimeNanoseconds
        if Bundle.main.executableURL?.lastPathComponent == "lsd" { throw ApplicationDiscoveryError.serviceUnavailable }
        guard let cls = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }
        let defaultWorkspace = NSSelectorFromString("defaultWorkspace")
        guard cls.responds(to: defaultWorkspace),
              let workspace = cls.perform(defaultWorkspace)?.takeUnretainedValue() as? NSObject else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }
        let selector = NSSelectorFromString("allInstalledApplications")
        guard workspace.responds(to: selector),
              let raw = workspace.perform(selector)?.takeUnretainedValue() as? [NSObject] else {
            throw ApplicationDiscoveryError.invalidResponse
        }
        // LaunchServices can transiently return an empty proxy array during early startup
        // or while its registration database is changing. Never publish/cache that as a
        // successful empty inventory: it would replace the last known-good application list.
        guard !raw.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }

        var results: [String: ApplicationDescriptor] = [:]
        var identifierReads = 0, urlReads = 0, nameReads = 0
        var shortVersionReads = 0, buildVersionReads = 0, executableReads = 0
        var missingIdentifier = 0, missingURL = 0, plistFallbacks = 0

        for proxy in raw {
            // Keep the R5.39.14 proxy contract: applicationIdentifier, not bundleIdentifier.
            let identifier = string("applicationIdentifier", on: proxy)
            if identifier != nil { identifierReads += 1 }
            guard let identifier, !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  identifier.count <= 255 else { missingIdentifier += 1; continue }

            let bundleURL = url("bundleURL", on: proxy)
            if bundleURL != nil { urlReads += 1 }
            guard let bundleURL else { missingURL += 1; continue }

            let name = string("localizedName", on: proxy); if name != nil { nameReads += 1 }
            let shortVersion = string("shortVersionString", on: proxy); if shortVersion != nil { shortVersionReads += 1 }
            let buildVersion = string("bundleVersion", on: proxy) ?? string("buildVersion", on: proxy)
            if buildVersion != nil { buildVersionReads += 1 }
            let executable = string("executableName", on: proxy); if executable != nil { executableReads += 1 }

            let needsPlist = name == nil || shortVersion == nil || buildVersion == nil || executable == nil
            let plist: [String: Any]
            if needsPlist { plistFallbacks += 1; plist = readInfoPlist(bundleURL) } else { plist = [:] }
            let classification = ApplicationClassificationPolicy.classify(bundleURL: bundleURL)
            results[identifier] = ApplicationDescriptor(
                bundleIdentifier: identifier,
                displayName: name ?? plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String ?? identifier,
                bundleURL: bundleURL, kind: classification.kind, classificationEvidence: classification.evidence,
                shortVersion: shortVersion ?? plist["CFBundleShortVersionString"] as? String,
                buildVersion: buildVersion ?? plist["CFBundleVersion"] as? String,
                executableName: executable ?? plist["CFBundleExecutable"] as? String,
                discoverySource: .launchServices)
        }

        // A non-empty proxy response with zero usable records is also treated as a
        // transient/malformed discovery result, not as proof that the device has no apps.
        guard !results.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        let diagnostics = ApplicationScanDiagnostics(
            rawProxyCount: raw.count, acceptedCount: results.count,
            rejectedMissingIdentifier: missingIdentifier, rejectedMissingBundleURL: missingURL,
            plistFallbackCount: plistFallbacks,
            fieldReads: ApplicationFieldReadCounts(identifier: identifierReads, bundleURL: urlReads,
                localizedName: nameReads, shortVersion: shortVersionReads, buildVersion: buildVersionReads,
                executableName: executableReads), durationMilliseconds: elapsed)
        return ApplicationDiscoveryResult(applications: Array(results.values), diagnostics: diagnostics)
    }

    private static func string(_ name: String, on object: NSObject) -> String? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let value = object.perform(selector)?.takeUnretainedValue() as? String,
              !value.isEmpty else { return nil }
        return value
    }

    private static func url(_ name: String, on object: NSObject) -> URL? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let value = value as? URL { return value }
        if let value = value as? NSURL { return value as URL }
        return nil
    }

    private static func readInfoPlist(_ bundleURL: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: bundleURL.appendingPathComponent("Info.plist")),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return [:] }
        return dictionary
    }


}

public struct AppleApplicationIconProvider: ApplicationIconProviding {
    public let providerIdentifier = "apple.uiimage.private-icon-lookup"
    public init() {}
    public func iconData(bundleIdentifier: String, scale: Double) async -> Data? {
        await Task.detached(priority: .utility) {
            guard let image = FKApplicationIconBridge.lookup(bundleIdentifier: bundleIdentifier, scale: CGFloat(scale)) else { return nil }
            return image.pngData()
        }.value
    }
}
#else
public struct LaunchServicesApplicationProvider: ApplicationDiscoveryProviding {
    public let providerIdentifier = "apple.launchservices.unavailable"
    public init() {}
    public func discoverApplications() async throws -> ApplicationDiscoveryResult { throw ApplicationDiscoveryError.unsupportedPlatform }
}
public struct AppleApplicationIconProvider: ApplicationIconProviding {
    public let providerIdentifier = "apple.icon.unavailable"
    public init() {}
    public func iconData(bundleIdentifier: String, scale: Double) async -> Data? { nil }
}
#endif
