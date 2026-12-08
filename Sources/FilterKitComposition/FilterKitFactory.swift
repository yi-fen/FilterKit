import FilterKitApplicationServices
import FilterKitPlatformImplementations
import FilterKitSharedState

/// Composition root. Only `sharedStore` owns process-wide observers and startup prewarming;
/// `makeStore()` remains side-effect-free for isolated tests or previews.
public enum FilterKitFactory {
    public static let sharedStore: FilterKitStore = {
        let store = buildStore()
        startObservingSystemChanges()
        Task.detached(priority: .utility) { _ = await store.refreshApplications(force: false) }
        return store
    }()

    /// Creates an isolated store without registering process-wide notifications or starting I/O.
    public static func makeStore() -> FilterKitStore { buildStore() }

    private static func buildStore() -> FilterKitStore {
        let discovery = LaunchServicesApplicationProvider()
        let icons = AppleApplicationIconProvider()
        let service = ApplicationService(provider: discovery)
        let iconService = ApplicationIconService(provider: icons)
        let imports = PluginImportService(files: LocalPluginFileAccess(), deployment: UnavailableInjectionDeployment(), packageInstaller: UnavailablePackageInstaller(), archiveReader: SafePluginArchiveReader())
        let batchImports = PluginImportBatchService(files: LocalPluginFileAccess(), deployment: UnavailableInjectionDeployment(), packageInstaller: UnavailablePackageInstaller(), archiveReader: SafePluginArchiveReader())
        return FilterKitStore(applicationService: service, iconService: iconService, pluginImportService: imports, pluginImportBatchService: batchImports)
    }

    private static let changeObserver = LaunchServicesApplicationsChangeObserver(onChange: {
        Task.detached(priority: .utility) {
            await sharedStore.markApplicationInventoryStale()
            _ = await sharedStore.refreshApplications(force: true)
        }
    }, onForeground: {
        // Respect the cache TTL on foreground; a recent warm snapshot avoids a redundant scan.
        Task.detached(priority: .utility) {
            _ = await sharedStore.refreshApplications(force: false)
        }
    })

    private static func startObservingSystemChanges() { _ = changeObserver }
}
