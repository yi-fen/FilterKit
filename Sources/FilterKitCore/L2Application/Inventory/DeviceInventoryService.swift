import Foundation

public struct DeviceInventoryService: Sendable {
    private let appScanner: ApplicationBundleScanner
    private let dpkgScanner: DpkgInventoryScanner
    private let injectionScanner: InjectionDirectoryPluginScanner
    public init(appScanner: ApplicationBundleScanner = .init(), dpkgScanner: DpkgInventoryScanner = .init(),
                injectionScanner: InjectionDirectoryPluginScanner = .init()) {
        self.appScanner = appScanner; self.dpkgScanner = dpkgScanner; self.injectionScanner = injectionScanner
    }

    public func scan(layout: InventoryPathLayout) -> InventoryScanReport {
        let apps = appScanner.scan(searchRoots: layout.applicationSearchRoots)
        let translator: (@Sendable (String) -> String?)? = layout.context.environment == .rootHide
            ? { @Sendable path in RuntimeJailbreakPathProviders.rootHidePath(for: path) } : nil
        let packages = dpkgScanner.scan(databaseDirectories: layout.dpkgDatabaseDirectories,
            jailbreakRoot: layout.context.jailbreakRoot, rootHidePathTranslator: translator)
        let injection = injectionScanner.scan(directories: layout.injectionDirectories, packages: packages.packages)
        let packageRecords = packages.packages.map { package -> DiscoveredPluginPackage in
            let supplemental = injection.packageSupplementalComponents[package.packageIdentifier] ?? []
            let components = Dictionary((package.components + supplemental).map { ($0.path, $0) },
                uniquingKeysWith: { first, _ in first }).values.sorted { $0.path < $1.path }
            return DiscoveredPluginPackage(packageIdentifier: package.packageIdentifier, name: package.name,
                version: package.version, architecture: package.architecture, maintainer: package.maintainer,
                description: package.description, status: package.status, components: components,
                isInjectionCandidate: package.isInjectionCandidate, databaseRoot: package.databaseRoot)
        }
        return InventoryScanReport(applications: apps.applications, packages: packageRecords,
            standalonePlugins: injection.plugins,
            warnings: apps.warnings + packages.warnings + injection.warnings + layout.context.evidence,
            scannedRoots: layout.applicationSearchRoots.map { $0.url.path } + layout.dpkgDatabaseDirectories.map(\.path)
                + layout.injectionDirectories.map(\.path),
            applicationScanComplete: apps.complete, packageScanComplete: packages.complete,
            injectionScanComplete: injection.complete)
    }
}
