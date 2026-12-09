#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

@MainActor
private final class ApplicationListModel: ObservableObject {
    @Published private(set) var applications: [ApplicationDescriptor]
    @Published var searchText = ""
    @Published var showSystemApplications = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasCompletedInitialScan = false
    @Published private(set) var scanMessage = ""

    private let provider = LaunchServicesApplicationProvider()
    private var lastRefresh = Date.distantPast
    private var changeObserver: LaunchServicesApplicationsChangeObserver?

    init() {
        // The authoritative inventory comes from LaunchServices, not a persisted snapshot.
        applications = []
        hasCompletedInitialScan = false
        changeObserver = LaunchServicesApplicationsChangeObserver { [weak self] in
            Task { @MainActor [weak self] in
                ApplicationIconProvider.invalidateAll()
                await self?.refresh(force: true)
            }
        }
    }

    var visibleApplications: [ApplicationDescriptor] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return applications.filter { app in
            (showSystemApplications || app.kind != .system)
                && (query.isEmpty
                    || app.displayName.localizedStandardContains(query)
                    || app.bundleIdentifier.localizedStandardContains(query))
        }
    }

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        guard force || Date().timeIntervalSince(lastRefresh) > 45 else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let result = try await provider.discoverApplications { [weak self] initialInventory in
                await MainActor.run {
                    guard let self, !initialInventory.isEmpty else { return }
                    self.applications = initialInventory
                    self.hasCompletedInitialScan = true
                }
            }
            guard !result.applications.isEmpty else {
                hasCompletedInitialScan = true
                return
            }
            applications = result.applications
            hasCompletedInitialScan = true
            lastRefresh = Date()
            scanMessage = String(
                format: NSLocalizedString("已发现 %d 个应用 · 首屏 %d ms · 完整扫描 %d ms", comment: "Application scan summary"),
                result.applications.count,
                Int(result.initialInventoryDurationMilliseconds),
                Int(result.durationMilliseconds)
            )
        } catch {
            // A transient LaunchServices failure never replaces the current in-memory inventory.
            hasCompletedInitialScan = true
            scanMessage = applications.isEmpty ? error.localizedDescription : "保留上次应用列表 · \(error.localizedDescription)"
        }
    }
}

public struct ApplicationsView: View {
    @StateObject private var model = ApplicationListModel()
    @State private var selectedApplication: ApplicationDescriptor?
    @State private var injectionTargetApplication: ApplicationDescriptor?
    @State private var showingImporter = false
    @State private var isBusy = false
    @State private var installationMessage = ""

    public init() {}

    public var body: some View {
        NavigationView {
            List {
                if model.visibleApplications.isEmpty {
                    if !model.hasCompletedInitialScan && model.applications.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("正在读取应用列表…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "square.grid.2x2").font(.largeTitle).foregroundStyle(.secondary)
                            Text("没有找到应用").font(.headline)
                            Text("可以刷新应用列表，或调整搜索条件。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .listRowSeparator(.hidden)
                    }
                } else {
                    ForEach(model.visibleApplications) { application in
                        Button {
                            injectionTargetApplication = application
                            selectedApplication = application
                        } label: {
                            SharedApplicationRow(
                                bundleIdentifier: application.bundleIdentifier,
                                displayName: application.displayName,
                                badges: application.kind == .unknown ? ["未分类"] : [],
                                trailingSystemImage: selectedApplication?.bundleIdentifier == application.bundleIdentifier ? "checkmark.circle.fill" : nil
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Applications")
            .searchable(text: $model.searchText, prompt: "搜索应用名称或 Bundle ID")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Toggle("显示系统应用", isOn: $model.showSystemApplications)
                        Button {
                            Task { await model.refresh(force: true) }
                        } label: {
                            Label("刷新应用列表", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingImporter = true
                    } label: {
                        if isBusy { ProgressView() }
                        else { Image(systemName: "plus") }
                    }
                    .disabled(isBusy)
                    .accessibilityLabel("注入插件")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    if let injectionTargetApplication {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("目标：\(injectionTargetApplication.displayName)").lineLimit(1)
                        }
                        .font(.footnote)
                    } else {
                        Text("选择一个应用，再使用右上角 + 注入插件。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if !installationMessage.isEmpty {
                        Text(installationMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    } else if !model.scanMessage.isEmpty {
                        Text(model.scanMessage)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 9)
                .background(.bar)
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                handleSelection(result)
            }
            .sheet(item: $selectedApplication) { application in
                ApplicationDetailView(application: application)
            }
            .task { await model.refresh(force: true) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Reconcile after returning from Settings or an installer; bypass the throttle.
                Task { await model.refresh(force: true) }
            }
            .onChange(of: model.applications) { updatedApplications in
                if let selectedApplication {
                    self.selectedApplication = updatedApplications.first {
                        $0.bundleIdentifier == selectedApplication.bundleIdentifier
                    }
                }
                if let injectionTargetApplication {
                    self.injectionTargetApplication = updatedApplications.first {
                        $0.bundleIdentifier == injectionTargetApplication.bundleIdentifier
                    }
                }
            }
        }
    }

    private func handleSelection(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, !urls.isEmpty else {
            if case let .failure(error) = result { installationMessage = error.localizedDescription }
            return
        }
        let scopedURLs = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        let selectedURLs = scopedURLs.map(\.0)
        let targetBundleIdentifier = injectionTargetApplication?.bundleIdentifier
        isBusy = true
        installationMessage = "正在识别并处理 \(selectedURLs.count) 个文件…"

        Task.detached(priority: .userInitiated) {
            let results = PluginInstallationService().install(selectedURLs, targetBundleIdentifier: targetBundleIdentifier, source: .applicationsManual)
            for (url, scoped) in scopedURLs where scoped { url.stopAccessingSecurityScopedResource() }
            let output = results.map { result in
                let status = result.status == .failed ? "失败" : (result.status == .deployed ? "文件已部署·等待目标应用重新启动（尚未确认运行时加载）" : "已安装")
                let paths = result.installedPaths.isEmpty ? "" : "\n" + result.installedPaths.joined(separator: "\n")
                return "[\(status)] \(result.pluginIdentifier)：\(result.message)\(paths)"
            }.joined(separator: "\n\n")
            await MainActor.run {
                installationMessage = output.isEmpty ? "所选文件没有需要处理的插件。" : output
                isBusy = false
                if results.contains(where: { $0.status != .failed }) {
                    NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
                }
            }
        }
    }
}

@MainActor
private struct ApplicationDetailView: View {
    let application: ApplicationDescriptor

    @Environment(\.dismiss) private var dismiss
    @State private var plugins: [ApplicationPluginDescriptor] = []
    // Start false so the initial .task is not rejected by the in-flight guard.
    @State private var isLoading = false
    @State private var needsReload = false
    @State private var errorMessage = ""
    @State private var isChangingPlugin: String?
    @State private var showingImporter = false
    @State private var isInstalling = false
    @State private var installationMessage = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    HStack(spacing: 12) {
                        ApplicationIconView(bundleIdentifier: application.bundleIdentifier)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(application.displayName).font(.headline)
                            Text(application.bundleIdentifier)
                                .font(.caption).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 5)
                    Button {
                        showingImporter = true
                    } label: {
                        HStack {
                            Label("注入插件到此应用", systemImage: "plus.circle.fill")
                            Spacer()
                            if isInstalling { ProgressView() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isInstalling)
                    Text("支持 dylib、plist、ZIP 和 DEB。缺少 plist 的原生 dylib 会自动生成仅关联此应用的 Filter 配置。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !installationMessage.isEmpty {
                    Section("注入结果") {
                        Text(installationMessage)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }

                if !plugins.isEmpty {
                    Section("关联插件") {
                        ForEach(plugins) { plugin in
                            HStack(spacing: 10) {
                                Image(systemName: "puzzlepiece.extension.fill")
                                    .font(.title3).foregroundStyle(.tint)
                                    .frame(width: 34, height: 34)
                                    .background(Color(uiColor: .secondarySystemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(plugin.displayName).font(.body).lineLimit(1)
                                    Text(plugin.identifier).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(associationLabel(plugin.associationKind))
                                        if let version = plugin.version { Text("v\(version)") }
                                        Text(ownershipLabel(plugin.ownership))
                                        if let package = plugin.dpkgPackage { Text(package.identifier) }
                                    }
                                    .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Toggle(plugin.identifier, isOn: Binding(
                                    get: { plugin.isEnabledForApplication },
                                    set: { setPluginEnabled($0, plugin: plugin) }
                                ))
                                .labelsHidden()
                                .disabled(!plugin.isFilterKitManaged || isChangingPlugin != nil)
                            }
                        }
                    }
                }

                if isLoading {
                    HStack { ProgressView(); Text("正在读取关联插件…").foregroundStyle(.secondary) }
                }
                if !errorMessage.isEmpty {
                    Section { Text(errorMessage).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("应用详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task { reloadPlugins() }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .onReceive(NotificationCenter.default.publisher(for: .filterKitPluginInventoryDidChange)) { _ in
                reloadPlugins()
            }
        }
    }

    private func ownershipLabel(_ ownership: PluginOwnership) -> String {
        switch ownership {
        case .filterKit: return "FilterKit 管理"
        case .dpkg: return "DPKG 管理"
        case .externalOrUnknown: return "外部 / 未知 · 只读"
        }
    }

    private func associationLabel(_ kind: PluginAssociationKind) -> String {
        switch kind {
        case .exclusive: return "独占关联"
        case .extended: return "扩展关联"
        case .exclusiveAndExtended: return "独占关联 + 扩展关联"
        }
    }

    private func reloadPlugins() {
        guard !isLoading else {
            needsReload = true
            return
        }
        isLoading = true
        let currentApplication = application
        Task {
            do {
                // Filesystem and dpkg ownership reads stay off the main/UI thread.
                let result = try await Task.detached(priority: .userInitiated) {
                    try ApplicationPluginService().plugins(for: currentApplication)
                }.value
                plugins = result
                errorMessage = ""
            } catch {
                plugins = []
                errorMessage = error.localizedDescription
            }
            isLoading = false
            if needsReload {
                needsReload = false
                reloadPlugins()
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, !urls.isEmpty else {
            if case let .failure(error) = result { installationMessage = error.localizedDescription }
            return
        }
        let scopedURLs = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        isInstalling = true
        installationMessage = "正在识别插件，并准备部署到 \(application.displayName)…"
        let targetBundleIdentifier = application.bundleIdentifier

        Task.detached(priority: .userInitiated) {
            let results = PluginInstallationService().install(
                scopedURLs.map(\.0),
                targetBundleIdentifier: targetBundleIdentifier,
                source: .applicationsManual
            )
            for (url, scoped) in scopedURLs where scoped {
                url.stopAccessingSecurityScopedResource()
            }
            let output = results.map { result in
                let status = result.status == .failed ? "失败" : (result.status == .deployed ? "文件已部署·等待目标应用重新启动（尚未确认运行时加载）" : "已安装")
                let ownership: String
                switch result.ownership {
                case .filterKit: ownership = "FilterKit Native"
                case .dpkg: ownership = "DPKG"
                case .externalOrUnknown: ownership = "未知归属"
                }
                let paths = result.installedPaths.isEmpty ? "" : "\n" + result.installedPaths.joined(separator: "\n")
                return "[\(status)] \(result.pluginIdentifier) · \(ownership)：\(result.message)\(paths)"
            }.joined(separator: "\n\n")
            await MainActor.run {
                installationMessage = output.isEmpty ? "所选文件没有需要处理的插件。" : output
                isInstalling = false
                if results.contains(where: { $0.status != .failed }) {
                    NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: nil)
                    reloadPlugins()
                }
            }
        }
    }

    private func setPluginEnabled(_ enabled: Bool, plugin: ApplicationPluginDescriptor) {
        guard plugin.isFilterKitManaged, isChangingPlugin == nil else { return }
        isChangingPlugin = plugin.identifier
        let currentApplication = application
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ApplicationPluginService().setEnabled(enabled, plugin: plugin, for: currentApplication)
                }.value
                errorMessage = ""
            } catch {
                errorMessage = error.localizedDescription
            }
            isChangingPlugin = nil
            reloadPlugins()
        }
    }
}

/// Shared icon component for Applications and future Plugins association rows.
/// It resolves icons lazily and uses the same process-wide cache for every page.
public struct ApplicationIconView: View {
    public let bundleIdentifier: String
    @State private var icon: UIImage?

    public init(bundleIdentifier: String) {
        self.bundleIdentifier = bundleIdentifier
    }

    public var body: some View {
        Group {
            if let icon {
                Image(uiImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(.tertiary)
                    .padding(9)
            }
        }
        .frame(width: 48, height: 48)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .task(id: bundleIdentifier) {
            await loadIcon()
        }
        .onReceive(NotificationCenter.default.publisher(for: .filterKitApplicationIconsDidChange)) { _ in
            icon = nil
            Task { await loadIcon() }
        }
    }

    @MainActor
    private func loadIcon() async {
        let identifier = bundleIdentifier
        let scale = UIScreen.main.scale
        let result = await Task.detached(priority: .utility) {
            ApplicationIconResult(image: ApplicationIconProvider.icon(bundleIdentifier: identifier, scale: scale))
        }.value
        icon = result.image
    }
}
#endif
