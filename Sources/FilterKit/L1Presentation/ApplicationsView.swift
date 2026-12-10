#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import Combine
import UniformTypeIdentifiers

@MainActor
private final class ApplicationListModel: ObservableObject {
    @Published private(set) var applications: [ApplicationDescriptor] = []
    @Published var searchText = ""
    @Published var showSystemApplications = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasCompletedInitialScan = false
    @Published private(set) var scanMessage = ""

    private let inventory = ApplicationInventoryStore.shared
    private var cancellables = Set<AnyCancellable>()

    init() {
        applications = inventory.applications
        scanMessage = inventory.scanMessage
        inventory.$applications.sink { [weak self] value in
            Task { @MainActor [weak self] in
                self?.applications = value
                self?.hasCompletedInitialScan = true
            }
        }.store(in: &cancellables)
        inventory.$scanMessage.sink { [weak self] value in
            Task { @MainActor [weak self] in self?.scanMessage = value }
        }.store(in: &cancellables)
        inventory.$isRefreshing.sink { [weak self] value in
            Task { @MainActor [weak self] in self?.isRefreshing = value }
        }.store(in: &cancellables)
    }

    var visibleApplications: [ApplicationDescriptor] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return applications.filter { app in
            (showSystemApplications || app.kind != .system)
                && (query.isEmpty || app.displayName.localizedStandardContains(query)
                    || app.bundleIdentifier.localizedStandardContains(query))
        }
    }

    func refresh(force: Bool = false) async {
        await inventory.refresh(force: force)
        hasCompletedInitialScan = true
    }
}

public struct ApplicationsView: View {
    @StateObject private var model = ApplicationListModel()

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
                        NavigationLink {
                            ApplicationDetailView(application: application)
                        } label: {
                            SharedApplicationRow(
                                bundleIdentifier: application.bundleIdentifier,
                                displayName: application.displayName,
                                badges: application.kind == .unknown ? ["未分类"] : []
                            )
                        }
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
            }
            .task { await model.refresh(force: true) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Reconcile after returning from Settings or an installer; bypass the throttle.
                Task { await model.refresh(force: true) }
            }
        }
    }


}

@MainActor
private struct ApplicationDetailView: View {
    let application: ApplicationDescriptor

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
        List {
                // Application identity and metadata are intentionally the first
                // module; injection actions are presented immediately below it.
                applicationMetadataSection

                Section("注入") {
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
            .task { reloadPlugins() }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .onReceive(NotificationCenter.default.publisher(for: .filterKitPluginInventoryDidChange)) { _ in
                reloadPlugins()
            }
    }

    private var applicationMetadataSection: some View {
        let info = applicationInfo
        return Section("应用信息") {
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
            metadataRow("应用版本", application.shortVersion ?? info["CFBundleShortVersionString"] as? String)
            metadataRow("构建版本", info["CFBundleVersion"] as? String)
            metadataRow("可执行文件", info["CFBundleExecutable"] as? String)
            metadataRow("开发团队", application.teamIdentifier ?? info["TeamIdentifier"] as? String)
            metadataRow("应用类型", application.applicationType ?? (application.kind == .user ? "User" : application.kind == .system ? "System" : nil))
            metadataRow("安装路径", application.bundleURL.path)
        }
    }

    private var applicationInfo: [String: Any] {
        let infoURL = application.bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return [:] }
        return root
    }

    @ViewBuilder
    private func metadataRow(_ title: String, _ value: String?) -> some View {
        if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            HStack(alignment: .top) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }.font(.footnote)
        }
    }

    private func ownershipLabel(_ ownership: PluginOwnership) -> String {
        switch ownership {
        case .filterKit: return "FilterKit 管理"
        case .dpkg: return "DPKG 管理"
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
        isInstalling = true
        installationMessage = "正在读取并识别插件，准备部署到 \(application.displayName)…"
        let targetBundleIdentifier = application.bundleIdentifier

        Task.detached(priority: .userInitiated) {
            // Start and stop security scopes in the same import task. A false
            // return is valid for URLs that do not require scoped access.
            let scopedURLs = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer {
                for (url, scoped) in scopedURLs where scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let results: [PluginInstallResult]
            do {
                // Keep coordinated read access alive through inspection and the
                // direct stream into the persona-99 receiver in ElleKit's directory.
                results = try ExternalFileAccessService().withCoordinatedReads(urls) { coordinatedURLs in
                    PluginInstallationService().install(
                        coordinatedURLs,
                        targetBundleIdentifier: targetBundleIdentifier
                    )
                }
            } catch {
                results = [PluginInstallResult(status: .failed,
                    pluginIdentifier: "文件读取", message: error.localizedDescription)]
            }
            let output = results.map { result in
                let status = result.status == .failed ? "失败" : (result.status == .deployed ? "文件已部署·等待目标应用重新启动（尚未确认运行时加载）" : "已安装")
                let ownership = result.status == .installedByDPKG ? "DPKG" : "FilterKit Native"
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
