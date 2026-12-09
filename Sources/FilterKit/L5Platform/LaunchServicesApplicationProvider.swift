import Foundation

#if canImport(ObjectiveC) && canImport(UIKit)
import ObjectiveC
import UIKit
#endif

/// LaunchServices inventory adapter. It publishes one complete descriptor per installed
/// application so presentation never swaps provisional metadata for a second scan phase.
public struct LaunchServicesApplicationProvider: Sendable {
    public init() {}

    public func discoverApplications() async throws -> ApplicationScanResult {
        try await discoverApplications(onInitialInventory: { _ in })
    }

    /// Builds one complete, stable inventory and publishes it once. No provisional
    /// descriptors are sent to the UI, so names/classification/order cannot jump later.
    public func discoverApplications(
        onInitialInventory: @escaping @Sendable ([ApplicationDescriptor]) async -> Void
    ) async throws -> ApplicationScanResult {
        try await Task.detached(priority: .userInitiated) {
            let result = try Self.scan()
            await onInitialInventory(result.applications)
            return result
        }.value
    }

    private static func scan() throws -> ApplicationScanResult {
        let start = DispatchTime.now().uptimeNanoseconds
        #if canImport(ObjectiveC) && canImport(UIKit)
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }
        let workspaceSelector = NSSelectorFromString("defaultWorkspace")
        guard workspaceClass.responds(to: workspaceSelector),
              let workspace = workspaceClass.perform(workspaceSelector)?.takeUnretainedValue() as? NSObject else {
            throw ApplicationDiscoveryError.serviceUnavailable
        }
        let applicationsSelector = NSSelectorFromString("allInstalledApplications")
        guard workspace.responds(to: applicationsSelector),
              let proxies = workspace.perform(applicationsSelector)?.takeUnretainedValue() as? [NSObject] else {
            throw ApplicationDiscoveryError.invalidResponse
        }
        guard !proxies.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }

        var byIdentifier: [String: ApplicationDescriptor] = [:]
        byIdentifier.reserveCapacity(proxies.count)
        for proxy in proxies {
            guard let identifier = string("applicationIdentifier", from: proxy),
                  !identifier.isEmpty,
                  let bundleURL = url("bundleURL", from: proxy) else { continue }
            let applicationType = string("applicationType", from: proxy)
            let proxyName = string("localizedName", from: proxy)
            let name = (proxyName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? proxyName! : (fallbackDisplayName(at: bundleURL) ?? identifier)
            byIdentifier[identifier] = ApplicationDescriptor(
                bundleIdentifier: identifier,
                displayName: name,
                bundleURL: bundleURL,
                kind: ApplicationClassification.classify(applicationType: applicationType, bundleURL: bundleURL),
                applicationType: applicationType,
                teamIdentifier: string("teamID", from: proxy),
                shortVersion: string("shortVersionString", from: proxy)
            )
        }
        guard !byIdentifier.isEmpty else { throw ApplicationDiscoveryError.emptyInventory }
        let applications = sorted(Array(byIdentifier.values))
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return ApplicationScanResult(applications: applications,
            durationMilliseconds: elapsed, rawCount: proxies.count,
            initialInventoryDurationMilliseconds: elapsed)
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
