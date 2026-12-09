import Foundation
import FilterKitCore
import FilterKitApplicationServices

/// The single shared application inventory and UI state owner.
public actor FilterKitStore {
    private let applicationService: ApplicationService
    private let iconService: ApplicationIconService?
    private let pluginImportService: PluginImportService?
    private let pluginImportBatchService: PluginImportBatchService?
    private(set) public var applicationState = ApplicationState()
    private(set) public var operationState = OperationState()
    private var activeApplicationRefreshes = 0

    public init(applicationService: ApplicationService, iconService: ApplicationIconService? = nil, pluginImportService: PluginImportService? = nil, pluginImportBatchService: PluginImportBatchService? = nil) {
        self.applicationService = applicationService; self.iconService = iconService; self.pluginImportService = pluginImportService; self.pluginImportBatchService = pluginImportBatchService
    }

    @discardableResult
    public func refreshApplications(force: Bool = false) async -> ApplicationState {
        // ApplicationCache already single-flights discovery. Do not supersede an earlier
        // Store caller: doing so can return its stale empty state to the visible view while
        // a competing startup/foreground refresh later updates the Store without notifying
        // that view model. Count callers instead and let the shared cache arbitrate freshness.
        activeApplicationRefreshes += 1
        applicationState.isLoading = true
        applicationState.lastError = nil
        do {
            let snapshot = try await applicationService.applications(forceRefresh: force)
            applicationState.applications = snapshot.applications
            applicationState.lastScannedAt = snapshot.scannedAt
            applicationState.scanDiagnostics = snapshot.diagnostics
            applicationState.lastError = nil
            await iconService?.reconcile(availableBundleIdentifiers: Set(snapshot.applications.map(\.bundleIdentifier)))
        } catch {
            if !(error is CancellationError) {
                applicationState.lastError = String(describing: error)
            }
            // Retain the last successful inventory and its diagnostics on transient failures.
        }
        activeApplicationRefreshes = max(0, activeApplicationRefreshes - 1)
        applicationState.isLoading = activeApplicationRefreshes > 0
        return applicationState
    }

    @discardableResult
    public func loadWarmApplications() async -> ApplicationState {
        if let snapshot = await applicationService.applicationSnapshot() {
            applicationState.applications = snapshot.applications
            applicationState.lastScannedAt = snapshot.scannedAt
            applicationState.scanDiagnostics = snapshot.diagnostics
            await iconService?.reconcile(availableBundleIdentifiers: Set(snapshot.applications.map(\.bundleIdentifier)))
        }
        return applicationState
    }

    public func currentApplicationState() -> ApplicationState { applicationState }
    public func setApplicationSearchText(_ value: String) { applicationState.searchText = value }
    public func setIncludesSystemApplications(_ value: Bool) { applicationState.includesSystemApplications = value }

    public func applicationIconData(bundleIdentifier: String, scale: Double) async -> Data? {
        await iconService?.iconData(bundleIdentifier: bundleIdentifier, scale: scale)
    }

    public func markApplicationInventoryStale() async { await applicationService.markInventoryStale() }
}


// MARK: - Application-scoped plugin import
extension FilterKitStore {
    public func inspectPluginImport(fileURL: URL, targetBundleIdentifier: String) async throws -> PluginImportInspection {
        guard let pluginImportService else { throw PluginImportError.importServiceUnavailable }
        operationState.isRunning = true; operationState.currentOperation = "pluginImportInspection"
        operationState.lastError = nil; operationState.lastResult = nil
        do {
            let inspection = try await pluginImportService.inspect(.init(fileURL: fileURL, targetBundleIdentifier: targetBundleIdentifier))
            operationState.importInspection = inspection
            operationState.isRunning = false; operationState.currentOperation = nil
            return inspection
        } catch {
            operationState.isRunning = false; operationState.currentOperation = nil
            operationState.lastError = String(describing: error)
            throw error
        }
    }

    public func executePluginImport(_ inspection: PluginImportInspection, targetBundleIdentifier: String) async -> InjectionOperationResult {
        guard let pluginImportService else { return .init(status: .blocked, message: "Import service unavailable.") }
        operationState.isRunning = true; operationState.currentOperation = "pluginImportExecution"
        let result = await pluginImportService.execute(inspection, targetBundleIdentifier: targetBundleIdentifier)
        operationState.lastResult = result
        operationState.isRunning = false; operationState.currentOperation = nil
        return result
    }
    public func currentOperationState() -> OperationState { operationState }
}


// MARK: - Unified multi-file / ZIP import batch
extension FilterKitStore {
    public func inspectPluginImportBatch(fileURLs: [URL], targetBundleIdentifier: String) async throws -> PluginImportBatchInspection {
        guard let service = pluginImportBatchService else { throw PluginImportError.importServiceUnavailable }
        operationState.isRunning = true; operationState.currentOperation = "pluginImportBatchInspection"
        defer { operationState.isRunning = false; operationState.currentOperation = nil }
        let requests = fileURLs.map { PluginImportRequest(fileURL: $0, targetBundleIdentifier: targetBundleIdentifier) }
        return try await service.inspectBatch(requests)
    }

    public func executePluginImportBatch(_ batch: PluginImportBatchInspection) async -> PluginImportBatchResult {
        guard let service = pluginImportBatchService else {
            return PluginImportBatchResult(results: [.init(status: .blocked, message: "Import service unavailable.")])
        }
        operationState.isRunning = true; operationState.currentOperation = "pluginImportBatchExecution"
        let result = await service.executeBatch(batch)
        operationState.lastError = result.failedCount == 0 ? nil : "Batch contains failed items."
        operationState.isRunning = false; operationState.currentOperation = nil
        return result
    }
}
