import Foundation

public struct InventoryReconciliationResult: Equatable, Sendable {
    public let discoveredApplications: Int
    public let discoveredPackages: Int
    public let discoveredStandalonePlugins: Int
    public let addedApplications: Int
    public let updatedApplications: Int
    public let removedStaleApplications: Int
    public let addedPackages: Int
    public let updatedPackages: Int
    public let removedStalePackages: Int
    public let addedStandalonePlugins: Int
    public let updatedStandalonePlugins: Int
    public let removedStaleStandalonePlugins: Int
}

/// Reconciles read-only device inventory. Existing UUIDs, the plugin-global switch,
/// APP×plugin switches, and user extension relations survive package upgrades/scans.
public struct InventoryReconciliationService: Sendable {
    public init() {}

    public func apply(_ report: InventoryScanReport, applications: ApplicationRepository,
                      plugins: PluginRepository) async throws -> InventoryReconciliationResult {
        let oldApps = try await applications.all()
        let oldPlugins = try await plugins.all()
        var appMap: [String: InstalledApplication] = [:]
        for app in oldApps where appMap[app.bundleIdentifier.lowercased()] == nil {
            appMap[app.bundleIdentifier.lowercased()] = app
        }
        var addedApps = 0, updatedApps = 0
        for discovered in report.applications {
            let key = discovered.bundleIdentifier.lowercased()
            let value = InstalledApplication(bundleIdentifier: discovered.bundleIdentifier,
                displayName: discovered.displayName, bundleURL: discovered.bundleURL.path,
                version: discovered.version, shortVersion: discovered.shortVersion,
                isSystemApplication: discovered.isSystemApplication, isDiscovered: true,
                isManuallyManaged: appMap[key]?.isManuallyManaged ?? false,
                isJailbreakApplication: discovered.isJailbreakApplication)
            if appMap[key] == nil { addedApps += 1 } else { updatedApps += 1 }
            appMap[key] = value
        }
        let discoveredAppIDs = Set(report.applications.map { $0.bundleIdentifier.lowercased() })
        let staleApps = report.applicationScanComplete
            ? appMap.values.filter { $0.isDiscovered && !$0.isManuallyManaged && !discoveredAppIDs.contains($0.bundleIdentifier.lowercased()) }.count : 0
        if report.applicationScanComplete {
            appMap = appMap.filter { !$0.value.isDiscovered || $0.value.isManuallyManaged || discoveredAppIDs.contains($0.key) }
        }
        try await applications.saveAll(Array(appMap.values))

        let oldPackagePlugins = oldPlugins.filter { $0.packageIdentifier != nil }
        let oldStandalonePlugins = oldPlugins.filter { $0.packageIdentifier == nil && $0.inventoryIdentity != nil }
        var manualPlugins = oldPlugins.filter { $0.packageIdentifier == nil && $0.inventoryIdentity == nil }
        var packageMap: [String: Plugin] = [:]
        for plugin in oldPackagePlugins {
            if let key = plugin.packageIdentifier, packageMap[key] == nil { packageMap[key] = plugin }
        }
        let currentPackageIDs = Set(report.packages.map(\.packageIdentifier))
        if report.packageScanComplete {
            for (key, var value) in packageMap {
                value.isInstalled = currentPackageIDs.contains(key)
                packageMap[key] = value
            }
        }
        var addedPackages = 0, updatedPackages = 0
        for package in report.packages {
            let old = packageMap[package.packageIdentifier]
            let filterPaths = package.components.filter { $0.kind == .filterPlist }.map(\.path).sorted()
            let value = Plugin(id: old?.id ?? UUID(), name: package.name,
                bundleIdentifier: old?.bundleIdentifier, isGloballyEnabled: old?.isGloballyEnabled ?? true,
                originalFilter: old?.originalFilter, extendedBundleIdentifiers: old?.extendedBundleIdentifiers ?? [],
                ownership: .dpkg, packageIdentifier: package.packageIdentifier, packageStatus: package.status,
                packageMaintainer: package.maintainer, packageDescription: package.description,
                packageVersion: package.version,
                packageArchitecture: package.architecture, components: package.components,
                originalFilterFiles: filterPaths, isInventoryManaged: true, isInstalled: true)
            if old == nil { addedPackages += 1 } else { updatedPackages += 1 }
            packageMap[package.packageIdentifier] = value
        }
        let removedPackageCount = report.packageScanComplete
            ? oldPackagePlugins.filter { $0.isInstalled && !currentPackageIDs.contains($0.packageIdentifier ?? "") }.count : 0

        var standaloneMap: [String: Plugin] = [:]
        for plugin in oldStandalonePlugins {
            if let key = plugin.inventoryIdentity, standaloneMap[key] == nil { standaloneMap[key] = plugin }
        }
        let currentStandaloneIDs = Set(report.standalonePlugins.map(\.dylibPath))
        if report.injectionScanComplete {
            for (key, var value) in standaloneMap {
                value.isInstalled = currentStandaloneIDs.contains(key)
                standaloneMap[key] = value
            }
        }
        var addedStandalone = 0, updatedStandalone = 0
        for item in report.standalonePlugins {
            let old = standaloneMap[item.dylibPath]
            var components = [PluginComponent(path: item.dylibPath, kind: .dynamicLibrary, presence: .present)]
            if let plistPath = item.plistPath { components.append(.init(path: plistPath, kind: .filterPlist, presence: .present)) }
            let value = Plugin(id: old?.id ?? UUID(), name: item.displayName,
                bundleIdentifier: old?.bundleIdentifier, isGloballyEnabled: old?.isGloballyEnabled ?? true,
                originalFilter: old?.originalFilter, extendedBundleIdentifiers: old?.extendedBundleIdentifiers ?? [],
                inventoryIdentity: item.dylibPath, ownership: item.ownership,
                packageVersion: item.version, components: components,
                originalFilterFiles: item.plistPath.map { [$0] } ?? [], isInventoryManaged: true, isInstalled: true)
            if old == nil { addedStandalone += 1 } else { updatedStandalone += 1 }
            standaloneMap[item.dylibPath] = value
        }
        let removedStandaloneCount = report.injectionScanComplete
            ? oldStandalonePlugins.filter { $0.isInstalled && !currentStandaloneIDs.contains($0.inventoryIdentity ?? "") }.count : 0

        manualPlugins.append(contentsOf: packageMap.values)
        manualPlugins.append(contentsOf: standaloneMap.values)
        try await plugins.saveAll(manualPlugins)

        return InventoryReconciliationResult(discoveredApplications: report.applications.count,
            discoveredPackages: report.packages.count, discoveredStandalonePlugins: report.standalonePlugins.count,
            addedApplications: addedApps, updatedApplications: updatedApps, removedStaleApplications: staleApps,
            addedPackages: addedPackages,
            updatedPackages: updatedPackages, removedStalePackages: removedPackageCount,
            addedStandalonePlugins: addedStandalone, updatedStandalonePlugins: updatedStandalone,
            removedStaleStandalonePlugins: removedStandaloneCount)
    }
}
