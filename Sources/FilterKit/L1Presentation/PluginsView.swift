#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
private final class PluginListModel: ObservableObject {
    @Published private(set) var plugins: [PluginInventoryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage = ""
    @Published var searchText = ""

    var filteredPlugins: [PluginInventoryItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return plugins }
        return plugins.filter {
            $0.displayName.localizedStandardContains(query)
                || $0.identifier.localizedStandardContains(query)
                || $0.author?.localizedStandardContains(query) == true
        }
    }

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try PluginInventoryService().scan()
            }.value
            plugins = result
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

public struct PluginsView: View {
    @StateObject private var model = PluginListModel()

    public init() {}

    public var body: some View {
        NavigationView {
            List {
                if model.filteredPlugins.isEmpty {
                    if model.isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取当前插件目录…").foregroundStyle(.secondary)
                        }
                    } else if !model.errorMessage.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("无法读取插件").font(.headline)
                            Text(model.errorMessage).font(.footnote).foregroundStyle(.secondary)
                            Button("重新扫描") { Task { await model.reload() } }
                        }
                        .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "puzzlepiece.extension").font(.largeTitle).foregroundStyle(.secondary)
                            Text("没有发现插件").font(.headline)
                            Text("当前 ElleKit 插件目录中没有可识别的 dylib + plist 配对。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    }
                } else {
                    ForEach(model.filteredPlugins) { plugin in
                        NavigationLink {
                            PluginDetailView(plugin: plugin) {
                                Task { await model.reload() }
                            }
                        } label: {
                            PluginInventoryRow(plugin: plugin)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Plugins")
            .searchable(text: $model.searchText, prompt: "搜索插件名称或文件名")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Task { await model.reload() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.isLoading)
                }
            }
            .task { await model.reload() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await model.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .filterKitPluginInventoryDidChange)) { _ in
                Task { await model.reload() }
            }
        }
    }
}

private struct PluginInventoryRow: View {
    let plugin: PluginInventoryItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.displayName).font(.body).foregroundStyle(.primary).lineLimit(1)
                Text(plugin.identifier).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 8) {
                    Text(ByteCountFormatter.string(fromByteCount: plugin.fileSize, countStyle: .file))
                    if let version = plugin.version { Text("v\(version)") }
                    Text(ownershipLabel(plugin.ownership))
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                Text(informationStatusLabel(plugin.informationStatus))
                    .font(.caption2)
                    .foregroundStyle(plugin.informationStatus == .complete ? Color.secondary : Color.orange)
                if let author = plugin.author, !author.isEmpty {
                    Text(author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 5)
    }

    private func ownershipLabel(_ ownership: PluginOwnership) -> String {
        switch ownership {
        case .filterKit: return "FilterKit 管理"
        case .dpkg: return "DPKG 管理"
        case .externalOrUnknown: return "外部 / 归属待识别"
        }
    }

    private func informationStatusLabel(_ status: PluginInformationStatus) -> String {
        switch status {
        case .complete: return "注入信息完整"
        case .autoCompletable: return "缺少 plist · 可补全（部署时）"
        case .invalid: return "注入信息无效 · 待处理"
        case .missingDylib: return "缺少 dylib · 无法加载"
        case .unknown: return "安装信息未知"
        }
    }
}

@MainActor
private final class PluginDetailModel: ObservableObject {
    @Published private(set) var snapshot = PluginAssociationSnapshot(exclusiveBundleIdentifiers: [], extendedBundleIdentifiers: [])
    @Published private(set) var applications: [ApplicationDescriptor] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage = ""

    let plugin: PluginInventoryItem
    private let associations = ApplicationPluginService()
    private let applicationProvider = LaunchServicesApplicationProvider()

    init(plugin: PluginInventoryItem) { self.plugin = plugin }

    var allAssociatedBundleIDs: [String] { snapshot.allBundleIdentifiers }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let appScan = applicationProvider.discoverApplications()
            let currentSnapshot = try associations.associationSnapshot(for: plugin.fileReference)
            let scan = try await appScan
            snapshot = currentSnapshot
            applications = scan.applications
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setExtended(_ enabled: Bool, bundleID: String) {
        guard plugin.isFilterKitManaged,
              let app = applications.first(where: { $0.bundleIdentifier == bundleID }) else { return }
        do {
            try associations.setExtendedAssociation(enabled, plugin: plugin.fileReference, for: app)
            snapshot = try associations.associationSnapshot(for: plugin.fileReference)
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct PluginDetailView: View {
    let plugin: PluginInventoryItem
    let onChanged: () -> Void
    @StateObject private var model: PluginDetailModel
    @State private var showingApplicationPicker = false
    @State private var applicationSearch = ""
    @State private var showingUninstallConfirmation = false
    @State private var uninstallMessage = ""
    @State private var showingUninstallResult = false

    init(plugin: PluginInventoryItem, onChanged: @escaping () -> Void) {
        self.plugin = plugin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: PluginDetailModel(plugin: plugin))
    }

    private var filteredCandidates: [ApplicationDescriptor] {
        let query = applicationSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.applications.filter { app in
            !model.allAssociatedBundleIDs.contains(app.bundleIdentifier)
                && (query.isEmpty || app.displayName.localizedStandardContains(query)
                    || app.bundleIdentifier.localizedStandardContains(query))
        }
    }

    var body: some View {
        List {
            Section("插件信息") {
                detailValue("名称", plugin.displayName)
                detailValue("文件名", plugin.identifier)
                detailValue("大小", ByteCountFormatter.string(fromByteCount: plugin.fileSize, countStyle: .file))
                if let version = plugin.version { detailValue("版本", version) }
                if let author = plugin.author { detailValue("作者", author) }
                if let modifiedAt = plugin.modifiedAt {
                    detailValue("修改时间", DateFormatter.localizedString(from: modifiedAt, dateStyle: .medium, timeStyle: .short))
                }
                detailValue("文件归属", ownershipLabel(plugin.ownership))
                if let package = plugin.dpkgPackage {
                    detailValue("DPKG 包", package.identifier)
                    if let version = package.version { detailValue("包版本", version) }
                }
                detailValue("注入信息", informationStatusLabel(plugin.informationStatus))
                detailValue("Dylib", plugin.dylibURL.lastPathComponent)
                detailValue("Plist", plugin.plistURL.lastPathComponent + (plugin.informationStatus == .autoCompletable ? "（缺失）" : ""))
            }

            Section {
                if model.allAssociatedBundleIDs.isEmpty {
                    Text("暂无关联应用").foregroundStyle(.secondary)
                } else {
                    ForEach(model.allAssociatedBundleIDs, id: \.self) { bundleID in
                        associatedApplicationRow(bundleID)
                    }
                }
                if plugin.isFilterKitManaged && plugin.informationStatus == .complete {
                    Button {
                        applicationSearch = ""
                        showingApplicationPicker = true
                    } label: {
                        Label("添加扩展关联", systemImage: "plus.circle")
                    }
                } else {
                    Text("该插件当前不属于 FilterKit 可写入的文件，或文件归属尚未确认；关联配置只读。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("关联应用")
            } footer: {
                Text("独占关联来自插件原始 plist；扩展关联由 FilterKit 单独记录。两者在此统一展示。")
            }

            Section("插件卸载") {
                Button(role: .destructive) {
                    showingUninstallConfirmation = true
                } label: {
                    Label(plugin.ownership == .dpkg ? "卸载 DPKG 软件包" : "卸载插件", systemImage: "trash")
                }
                if plugin.ownership == .dpkg {
                    Text("DPKG 以软件包为单位卸载。如果同一个 DEB 包含多个插件，卸载会同时移除该包的全部组件。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if plugin.ownership == .externalOrUnknown {
                    Text("外部或未知归属插件不能由 FilterKit 直接删除。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if !model.errorMessage.isEmpty {
                Section { Text(model.errorMessage).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(plugin.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if model.isLoading && model.allAssociatedBundleIDs.isEmpty {
                ProgressView("正在读取插件关联…")
            }
        }
        .sheet(isPresented: $showingApplicationPicker) {
            NavigationView {
                List(filteredCandidates) { app in
                    Button {
                        model.setExtended(true, bundleID: app.bundleIdentifier)
                        showingApplicationPicker = false
                        onChanged()
                    } label: {
                        SharedApplicationRow(bundleIdentifier: app.bundleIdentifier,
                                             displayName: app.displayName,
                                             trailingSystemImage: "plus.circle")
                    }
                }
                .searchable(text: $applicationSearch, prompt: "搜索应用名称或 Bundle ID")
                .navigationTitle("选择关联应用")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { showingApplicationPicker = false } } }
            }
        }
        .confirmationDialog(plugin.ownership == .dpkg ? "卸载整个 DPKG 软件包？" : "卸载此插件？",
                            isPresented: $showingUninstallConfirmation, titleVisibility: .visible) {
            Button("确认卸载", role: .destructive) {
                Task.detached(priority: .userInitiated) {
                    do {
                        let inventory = try PluginInventoryService().scan()
                        if plugin.ownership == .dpkg {
                            guard let package = plugin.dpkgPackage else { throw PluginInstallError.ownershipUnknown }
                            // This confirmation is explicitly package-scoped. It is
                            // intentionally different from a per-component request.
                            try PluginUninstallationService().uninstallDPKGPackage(package.identifier)
                        } else {
                            try PluginUninstallationService().uninstall(plugin, inventory: inventory)
                        }
                        await MainActor.run {
                            uninstallMessage = "卸载操作已完成。"
                            showingUninstallResult = true
                            onChanged()
                        }
                    } catch {
                        await MainActor.run {
                            uninstallMessage = error.localizedDescription
                            showingUninstallResult = true
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(plugin.ownership == .dpkg
                ? "将通过 dpkg -r 卸载整个软件包，而不是单独删除当前 dylib。"
                : "仅删除 FilterKit Native 安装记录中、且位于当前 ElleKit 插件目录的文件。")
        }
        .alert("插件卸载", isPresented: $showingUninstallResult) {
            Button("好", role: .cancel) {}
        } message: { Text(uninstallMessage) }
        .task { await model.reload() }
    }

    private func ownershipLabel(_ ownership: PluginOwnership) -> String {
        switch ownership {
        case .filterKit: return "FilterKit"
        case .dpkg: return "DPKG"
        case .externalOrUnknown: return "外部 / 未知"
        }
    }

    private func informationStatusLabel(_ status: PluginInformationStatus) -> String {
        switch status {
        case .complete: return "完整"
        case .autoCompletable: return "可补全（尚未生成）"
        case .invalid: return "无效 / 需要处理"
        case .missingDylib: return "缺少 dylib / 无法加载"
        case .unknown: return "安装信息未知"
        }
    }

    private func detailValue(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func associatedApplicationRow(_ bundleID: String) -> some View {
        let app = model.applications.first { $0.bundleIdentifier == bundleID }
        let isExclusive = model.snapshot.exclusiveBundleIdentifiers.contains(bundleID)
        let isExtended = model.snapshot.extendedBundleIdentifiers.contains(bundleID)
        HStack(spacing: 8) {
            SharedApplicationRow(bundleIdentifier: bundleID,
                                 displayName: app?.displayName ?? bundleID,
                                 badges: (isExclusive ? ["独占关联"] : []) + (isExtended ? ["扩展关联"] : []) + (app == nil ? ["未安装"] : []))
            if isExtended && plugin.isFilterKitManaged && plugin.informationStatus == .complete {
                Button(role: .destructive) {
                    model.setExtended(false, bundleID: bundleID)
                    onChanged()
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("删除扩展关联")
            }
        }
        .padding(.vertical, 3)
    }

    private func associationBadge(_ title: String) -> some View {
        Text(title)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(Capsule())
    }
}
#endif
