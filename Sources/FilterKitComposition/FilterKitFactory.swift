import Foundation
import FilterKitApplicationServices
import FilterKitPlatformImplementations
import FilterKitPlatformAbstraction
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

    /// Runs the real iOS Persona 99 child-identity probe. This is diagnostic evidence only;
    /// deployment remains disabled until signature, ownership, write and rollback checks pass.
    public static func probePersona99() async throws -> PrivilegeCapability {
        let evidence = try await Persona99Capability().probeEvidence()
        return PrivilegeReadinessEvaluator.evaluate(.persona99Spawn, evidence: evidence)
    }

    /// Creates the concrete one-shot Persona 99 IPC client used by WorkerBackedPluginPairDeploymentBackend.
    /// This does not enable deployment by itself; the worker currently authenticates the caller but
    /// deliberately rejects pair operations until the real DPKG ownership provider and worker-side
    /// deployment command dispatcher are connected.
    public static func makeAuthenticatedPluginPairWorkerClient(environment: String) throws
        -> RuntimeAuthenticatedPluginPairWorkerClient {
        let info = Bundle.main.infoDictionary ?? [:]
        let teamIdentifier = (info["FilterKitSigningTeamIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard Bundle.main.bundleIdentifier == FilterKitCodeSigningIdentifiers.application else {
            throw RuntimePluginPairWorkerClientError.unauthenticatedParent
        }
        return try RuntimeAuthenticatedPluginPairWorkerClient(
            expectedWorkerSigningIdentifier: FilterKitCodeSigningIdentifiers.privilegedWorker,
            expectedTeamIdentifier: teamIdentifier,
            parentSigningIdentifier: FilterKitCodeSigningIdentifiers.application,
            environment: environment
        )
    }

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
