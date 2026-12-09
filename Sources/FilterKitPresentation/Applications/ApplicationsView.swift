#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import FilterKitCore
import FilterKitSharedState

@MainActor
public final class ApplicationsViewModel: ObservableObject {
    @Published public private(set) var applications: [ApplicationDescriptor] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var scanSummary: String?
    @Published public private(set) var importInspection: PluginImportInspection?
    @Published public private(set) var importBatchInspection: PluginImportBatchInspection?
    @Published public private(set) var importStatus: String?
    @Published public private(set) var isImporting = false
    // Search and visibility are presentation-only filters. Keep them local so each
    // keystroke never round-trips through the shared actor or republishes inventory.
    @Published public var searchText = ""
    @Published public var includesSystemApplications = false
    private let store: FilterKitStore

    public var visibleApplications: [ApplicationDescriptor] {
        ApplicationInventoryQuery.filterPreservingInventoryOrder(
            applications,
            searchText: searchText,
            filter: includesSystemApplications ? .includeSystem : .userOnly
        )
    }

    public init(store: FilterKitStore) { self.store = store }

    public func appear() async {
        let warm = await store.loadWarmApplications()
        publish(warm)
        await refresh(force: false)
    }

    public func refresh(force: Bool) async {
        isLoading = true
        let state = await store.refreshApplications(force: force)
        publish(state)
        isLoading = false
    }

    public func iconData(for app: ApplicationDescriptor, scale: Double) async -> Data? {
        await store.applicationIconData(bundleIdentifier: app.bundleIdentifier, scale: scale)
    }

    public func inspectPluginFile(_ url: URL, for app: ApplicationDescriptor) async {
        isImporting = true; importStatus = nil; importInspection = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { importInspection = try await store.inspectPluginImport(fileURL: url, targetBundleIdentifier: app.bundleIdentifier) }
        catch { importStatus = "Import inspection failed: \(error)" }
        isImporting = false
    }

    /// Selection, inspection and deployment are one user operation. Keep security-scoped
    /// access alive until deployment has consumed the selected source files.
    public func inspectPluginFiles(_ urls: [URL], for app: ApplicationDescriptor) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        importStatus = "Preparing plugin(s)…"
        importInspection = nil
        importBatchInspection = nil
        var accessed: [URL] = []
        defer {
            for url in accessed { url.stopAccessingSecurityScopedResource() }
            isImporting = false
        }
        do {
            for url in urls where url.startAccessingSecurityScopedResource() { accessed.append(url) }
            let batch = try await store.inspectPluginImportBatch(
                fileURLs: urls, targetBundleIdentifier: app.bundleIdentifier)
            importBatchInspection = batch
            importStatus = "Deploying \(batch.inspections.count) plugin(s)…"
            let result = await store.executePluginImportBatch(batch)
            switch result.status {
            case .succeeded:
                importStatus = "Success: \(result.succeededCount) plugin(s)."
            case .partiallySucceeded:
                importStatus = "Partially succeeded: \(result.succeededCount) succeeded, \(result.failedCount) failed."
            case .failed:
                importStatus = "Failed: \(result.failedCount) plugin(s)."
            }
            importBatchInspection = nil
        } catch {
            // Keep the visible message concise; detailed errors belong in diagnostics.
            importStatus = "Failed: plugin import could not be completed."
            importBatchInspection = nil
        }
    }

    public func executePluginImportBatch(for app: ApplicationDescriptor) async {
        guard let batch = importBatchInspection else { return }
        isImporting = true
        let result = await store.executePluginImportBatch(batch)
        switch result.status {
        case .succeeded: importStatus = "Success: \(result.succeededCount)"
        case .partiallySucceeded: importStatus = "Partially succeeded: \(result.succeededCount) succeeded, \(result.failedCount) failed"
        case .failed: importStatus = "Failed: \(result.failedCount)"
        }
        importBatchInspection = nil
        isImporting = false
    }

    public func setImportStatus(_ value: String) { importStatus = value }

    public func executePluginImport(for app: ApplicationDescriptor) async {
        guard let importInspection else { return }
        isImporting = true
        let result = await store.executePluginImport(importInspection, targetBundleIdentifier: app.bundleIdentifier)
        importStatus = "\(result.status.rawValue): \(result.message)"
        isImporting = false
    }

    private func publish(_ state: ApplicationState) {
        applications = state.applications
        errorMessage = state.lastError
        isLoading = state.isLoading
        if let diagnostics = state.scanDiagnostics {
            scanSummary = "\(diagnostics.acceptedCount)/\(diagnostics.rawProxyCount) apps · \(String(format: "%.1f", diagnostics.durationMilliseconds)) ms · plist fallback \(diagnostics.plistFallbackCount)"
        }
    }
}

public struct ApplicationsView: View {
    @StateObject private var model: ApplicationsViewModel
    public init(store: FilterKitStore) { _model = StateObject(wrappedValue: ApplicationsViewModel(store: store)) }

    public var body: some View {
        NavigationView {
            Group {
                if model.isLoading && model.applications.isEmpty {
                    ProgressView("Scanning applications…")
                } else if let error = model.errorMessage, model.applications.isEmpty {
                    VStack(spacing: 8) { Image(systemName: "app.dashed").font(.largeTitle); Text("Application scan unavailable").font(.headline); Text(error).font(.caption).foregroundStyle(.secondary) }.multilineTextAlignment(.center).padding()
                } else if model.applications.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2").font(.largeTitle)
                        Text("No applications").font(.headline)
                        Text("The application inventory is empty or unavailable. Pull to refresh or try again shortly.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Retry scan") { Task { await model.refresh(force: true) } }
                    }.padding()
                } else if model.visibleApplications.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").font(.largeTitle)
                        Text("No matching applications").font(.headline)
                        Text("Try another name or bundle identifier.").font(.caption).foregroundStyle(.secondary)
                        Button("Clear search") { model.searchText = "" }
                    }.multilineTextAlignment(.center).padding()
                } else {
                    VStack(spacing: 0) {
                        List(model.visibleApplications) { app in
                            NavigationLink(destination: ApplicationDetailView(application: app, model: model)) {
                                HStack(spacing: 12) {
                                    ApplicationIconTile(application: app, model: model)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(app.displayName).font(.body)
                                        Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if app.kind == .system { Text("System").font(.caption2).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .refreshable { await model.refresh(force: true) }
                        if let summary = model.scanSummary {
                            Text(summary).font(.caption2).foregroundStyle(.secondary).padding(.vertical, 5)
                        }
                    }
                }
            }
            .navigationTitle("Applications")
            .searchable(text: $model.searchText, prompt: "Name or Bundle ID")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Toggle("Show System Apps", isOn: $model.includesSystemApplications)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Task { await model.refresh(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .task { await model.appear() }
        }
    }
}

private struct ApplicationIconTile: View {
    let application: ApplicationDescriptor
    @ObservedObject var model: ApplicationsViewModel
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "app.fill").resizable().scaledToFit().padding(9).foregroundStyle(.secondary) }
        }
        .frame(width: 44, height: 44)
        .background(Color.secondary.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: application.bundleIdentifier) {
            guard let data = await model.iconData(for: application, scale: Double(displayScale)),
                  let decoded = UIImage(data: data) else { return }
            image = decoded
        }
    }
}

private struct DetailRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}

private struct ApplicationDetailView: View {
    let application: ApplicationDescriptor
    @ObservedObject var model: ApplicationsViewModel
    @State private var showingPluginPicker = false

    var body: some View {
        List {
            Section("Application") {
                DetailRow(title: "Name", value: application.displayName)
                DetailRow(title: "Bundle ID", value: application.bundleIdentifier)
                DetailRow(title: "Type", value: application.kind.rawValue.capitalized)
                DetailRow(title: "Classification Evidence", value: application.classificationEvidence.rawValue)
                if let version = application.shortVersion { DetailRow(title: "Version", value: version) }
                if let build = application.buildVersion { DetailRow(title: "Build", value: build) }
                if let executable = application.executableName { DetailRow(title: "Executable", value: executable) }
            }
            Section("Location") { Text(application.bundleURL?.path ?? "Unavailable").font(.footnote).textSelection(.enabled) }
            Section("Discovery") { DetailRow(title: "Source", value: application.discoverySource.rawValue) }
        }
        .navigationTitle(application.displayName)
        // Detail metadata is a form-like list; inline title avoids large-title overlap
        // with the first List section on iOS 15 NavigationView.
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if model.isImporting {
                    HStack(spacing: 8) { ProgressView(); Text(model.importStatus ?? "Processing…").font(.footnote) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let status = model.importStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { showingPluginPicker = true } label: {
                    Label("Inject Plugin", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isImporting)
            }
            .padding(.horizontal)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.regularMaterial)
        }
        .fileImporter(isPresented: $showingPluginPicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): if !urls.isEmpty { Task { await model.inspectPluginFiles(urls, for: application) } }
            case .failure(let error): model.setImportStatus("File selection failed: \(error.localizedDescription)")
            }
        }
    }
}
#endif
