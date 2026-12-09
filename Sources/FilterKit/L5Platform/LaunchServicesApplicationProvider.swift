import Foundation

#if canImport(ObjectiveC) && canImport(UIKit)
import ObjectiveC
import UIKit
#endif

/// Fast LaunchServices inventory adapter. It deliberately reads only the fields needed
/// to render the first application list; icons and secondary metadata are loaded separately.
public struct LaunchServicesApplicationProvider: Sendable {
    public init() {}

    public func discoverApplications() async throws -> ApplicationScanResult {
        try await discoverApplications(onInitialInventory: { _ in })
    }

    /// Publishes the minimal inventory as soon as it is available, then enriches it
    /// with optional LaunchServices metadata on the same background scan.
    public func discoverApplications(
        onInitialInventory: @escaping @Sendable ([ApplicationDescriptor]) async -> Void
    ) async throws -> ApplicationScanResult {
        try await Task.detached(priority: .userInitiated) {
            try await Self.scan(onInitialInventory: onInitialInventory)
        }.value
    }

    private static func scan(
        onInitialInventory: @Sendable ([ApplicationDescriptor]) async -> Void
    ) async throws -> ApplicationScanResult {
        let start = DispatchTime.now().uptimeNanoseconds
        #if canImport(ObjectiveC) && canImport(UIKit)
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }

        // TrollFools' imported `LSApplicationWorkspace.default()` maps to the
        // Objective-C class selector `defaultWorkspace`.
        let workspaceSelector = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: workspaceSelector),
              let workspace = workspaceClass.perform(workspaceSelector)?.takeUnretainedValue() as? NSObject else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }

        // Keep FilterKit's established allInstalledApplications() inventory contract.
        // TrollFools uses allApplications(); we borrow its useful proxy metadata, not
        // its broader inventory selector or injector-specific filtering rules.
        let applicationsSelector = NSSelectorFromString("allInstalledApplications")
        guard workspace.responds(to: applicationsSelector),
              let proxies = workspace.perform(applicationsSelector)?.takeUnretainedValue() as? [NSObject] else {
            throw ApplicationDiscoveryError.invalidResponse
        }
        guard !proxies.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }

        // Phase 1: read only the fields needed to paint the list. In particular,
        // do not call teamID/applicationType/version or read Info.plist for every app
        // before the first inventory can reach the UI.
        var initialByIdentifier: [String: ApplicationDescriptor] = [:]
        var proxyByIdentifier: [String: NSObject] = [:]
        initialByIdentifier.reserveCapacity(proxies.count)
        proxyByIdentifier.reserveCapacity(proxies.count)

        for proxy in proxies {
            guard let identifier = string("applicationIdentifier", from: proxy),
                  !identifier.isEmpty,
                  let bundleURL = url("bundleURL", from: proxy) else { continue }
            let name = string("localizedName", from: proxy) ?? identifier
            initialByIdentifier[identifier] = ApplicationDescriptor(
                bundleIdentifier: identifier,
                displayName: name,
                bundleURL: bundleURL,
                kind: ApplicationClassification.classify(bundleURL: bundleURL)
            )
            proxyByIdentifier[identifier] = proxy
        }

        guard !initialByIdentifier.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }
        let initialApplications = sorted(Array(initialByIdentifier.values))
        let initialElapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        await onInitialInventory(initialApplications)

        // Phase 2: enrich after the first list has been published. Optional selectors
        // and Info.plist fallback can be comparatively expensive on large inventories.
        var enrichedByIdentifier: [String: ApplicationDescriptor] = [:]
        enrichedByIdentifier.reserveCapacity(initialApplications.count)
        for (identifier, proxy) in proxyByIdentifier {
            guard let base = initialByIdentifier[identifier] else { continue }
            let applicationType = string("applicationType", from: proxy)
            let teamIdentifier = string("teamID", from: proxy)
            let shortVersion = string("shortVersionString", from: proxy)
            let displayName = base.displayName == identifier
                ? (fallbackDisplayName(at: base.bundleURL) ?? identifier)
                : base.displayName
            enrichedByIdentifier[identifier] = ApplicationDescriptor(
                bundleIdentifier: identifier,
                displayName: displayName,
                bundleURL: base.bundleURL,
                kind: ApplicationClassification.classify(
                    applicationType: applicationType,
                    bundleURL: base.bundleURL
                ),
                applicationType: applicationType,
                teamIdentifier: teamIdentifier,
                shortVersion: shortVersion
            )
        }
        let applications = sorted(Array(enrichedByIdentifier.values))
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return ApplicationScanResult(
            applications: applications,
            durationMilliseconds: elapsed,
            rawCount: proxies.count,
            initialInventoryDurationMilliseconds: initialElapsed
        )
        #else
        throw ApplicationDiscoveryError.unsupportedPlatform
        #endif
    }

    private static func sorted(_ applications: [ApplicationDescriptor]) -> [ApplicationDescriptor] {
        applications.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame
                ? $0.bundleIdentifier < $1.bundleIdentifier
                : order == .orderedAscending
        }
    }

    #if canImport(ObjectiveC) && canImport(UIKit)
    private static func string(_ selectorName: String, from object: NSObject) -> String? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() as? String,
              !value.isEmpty else { return nil }
        return value
    }

    private static func url(_ selectorName: String, from object: NSObject) -> URL? {
        let selector = NSSelectorFromString(selectorName)
        guard object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let value = value as? URL { return value }
        if let value = value as? NSURL { return value as URL }
        return nil
    }

    private static func fallbackDisplayName(at bundleURL: URL) -> String? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String
    }
    #endif
}

public enum ApplicationDiscoveryError: Error, LocalizedError, Sendable {
    case unsupportedPlatform
    case serviceUnavailable
    case invalidResponse
    case emptyInventory

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform: return "当前平台不支持 LaunchServices 应用扫描"
        case .serviceUnavailable: return "LaunchServices 服务暂不可用"
        case .invalidResponse: return "LaunchServices 返回的数据格式无效"
        case .emptyInventory: return "LaunchServices 暂未返回有效应用，保留上次应用列表"
        }
    }
}
