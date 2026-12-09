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
            plugins = try await Task.detached(priority: .userInitiated) {
                try PluginInventoryService().scan()
            }.value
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
                        }.padding(.vertical, 12)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "puzzlepiece.extension").font(.largeTitle).foregroundStyle(.secondary)
                            Text("没有发现插件").font(.headline)
                            Text("当前 ElleKit 插件目录中没有可配对的 dylib + plist 文件。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 32)
                    }
                } else {
                    ForEach(model.filteredPlugins) { plugin in
                        NavigationLink {
                            PluginDetailView(plugin: plugin) { Task { await model.reload() } }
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
                    }.disabled(model.isLoading)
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
                .font(.title2).foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.displayName).font(.body).foregroundStyle(.primary).lineLimit(1)
                HStack(spacing: 8) {
                    if let version = plugin.version { Text("v\(version)") }
                    Text(plugin.ownership == .dpkg ? "DPKG" : "FilterKit 文件管理")
                }.font(.caption2).foregroundStyle(.tertiary)
                if let author = plugin.author, !author.isEmpty {
                    Text(author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }.padding(.vertical, 5)
    }
}

@MainActor
private final class PluginDetailModel: ObservableObject {
    @Published private(set) var snapshot = PluginAssociationSnapshot(exclusiveBundleIdentifiers: [], extendedBundleIdentifiers: [])
    @Published private(set) var applications: [ApplicationDescriptor] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage = ""
    @Published private(set) var canManage = false

    let plugin: PluginInventoryItem
    private let associations = ApplicationPluginService()
    private let applicationProvider = LaunchServicesApplicationProvider()

    init(plugin: PluginInventoryItem) { self.plugin = plugin }
    var allAssociatedBundleIDs: [String] {
        var identifiers = snapshot.allBundleIdentifiers
        for app in applications where snapshot.exclusiveExecutableNames.contains(executableName(for: app) ?? "") {
            if !identifiers.contains(app.bundleIdentifier) { identifiers.append(app.bundleIdentifier) }
        }
        return identifiers
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let appScan = applicationProvider.discoverApplications()
            let currentSnapshot = try associations.associationSnapshot(for: plugin.fileReference)
            let scan = try await appScan
            snapshot = currentSnapshot
            applications = scan.applications
            canManage = scan.applications.contains { app in
                guard app.kind == .user else { return false }
                if currentSnapshot.allBundleIdentifiers.contains(app.bundleIdentifier) { return true }
                return currentSnapshot.exclusiveExecutableNames.contains(executableName(for: app) ?? "")
            }
            errorMessage = ""
        } catch {
            canManage = false
            errorMessage = error.localizedDescription
        }
    }

    private func executableName(for application: ApplicationDescriptor) -> String? {
        let infoURL = application.bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        return root["CFBundleExecutable"] as? String
    }

    func setExtended(_ enabled: Bool, bundleID: String) {
        guard canManage,
              let app = applications.first(where: { $0.bundleIdentifier == bundleID && $0.kind == .user }) else { return }
        let writableReference = PluginFileReference(identifier: plugin.identifier,
            dylibURL: plugin.dylibURL, plistURL: plugin.plistURL, isFilterKitManaged: true)
        do {
            try associations.setExtendedAssociation(enabled, plugin: writableReference, for: app)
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
            app.kind == .user && !model.allAssociatedBundleIDs.contains(app.bundleIdentifier)
                && (query.isEmpty || app.displayName.localizedStandardContains(query)
                    || app.bundleIdentifier.localizedStandardContains(query))
        }
    }

    var body: some View {
        List {
            Section("插件信息") {
                detailValue("名称", plugin.displayName)
                if let version = plugin.version { detailValue("版本", version) }
                if let author = plugin.author { detailValue("作者", author) }
                if let package = plugin.dpkgPackage {
                    detailValue("软件包", package.name ?? package.identifier)
                    detailValue("Package ID", package.identifier)
                    if let version = package.version { detailValue("软件包版本", version) }
                    if let author = package.author { detailValue("软件包作者", author) }
                } else {
                    detailValue("管理方式", "FilterKit 文件管理（非 DPKG）")
                }
            }

            Section {
                if model.allAssociatedBundleIDs.isEmpty {
                    Text("暂无关联应用").foregroundStyle(.secondary)
                } else {
                    ForEach(model.allAssociatedBundleIDs, id: \.self) { associatedApplicationRow($0) }
                }
                if model.canManage {
                    Button {
                        applicationSearch = ""
                        showingApplicationPicker = true
                    } label: {
                        Label("添加扩展关联", systemImage: "plus.circle")
                    }
                } else {
                    Text("没有关联到已安装的普通用户应用，当前插件只读。关联到系统应用不具备可写权限。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("关联应用") } footer: {
                Text("独占关联来自插件原始 plist；扩展关联由 FilterKit 单独记录。")
            }

            Section("插件卸载") {
                if model.canManage {
                    Button(role: .destructive) { showingUninstallConfirmation = true } label: {
                        Label(plugin.ownership == .dpkg ? "卸载 DPKG 软件包" : "强制卸载插件文件", systemImage: "trash")
                    }
                    if plugin.ownership == .dpkg {
                        Text("DPKG 按 Package Identifier 卸载整个软件包，同包其他插件组件也会一起移除。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("未能确认该插件属于哪个 DPKG 软件包。确认后将绕过来源识别，直接删除当前插件对应的 dylib 和 plist。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } else {
                    Text("没有关联到普通用户应用，当前插件只读，不能修改关联或卸载。")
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
        .overlay { if model.isLoading && model.allAssociatedBundleIDs.isEmpty { ProgressView("正在读取插件关联…") } }
        .sheet(isPresented: $showingApplicationPicker) {
            NavigationView {
                List(filteredCandidates) { app in
                    Button {
                        model.setExtended(true, bundleID: app.bundleIdentifier)
                        showingApplicationPicker = false
                        onChanged()
                    } label: {
                        SharedApplicationRow(bundleIdentifier: app.bundleIdentifier,
                            displayName: app.displayName, trailingSystemImage: "plus.circle")
                    }
                }
                .searchable(text: $applicationSearch, prompt: "搜索普通应用名称或 Bundle ID")
                .navigationTitle("选择关联应用")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { showingApplicationPicker = false } } }
            }
        }
        .confirmationDialog(plugin.ownership == .dpkg ? "卸载整个 DPKG 软件包？" : "强制删除插件文件？",
            isPresented: $showingUninstallConfirmation, titleVisibility: .visible) {
            Button(plugin.ownership == .dpkg ? "确认卸载软件包" : "确认强制删除", role: .destructive) {
                Task.detached(priority: .userInitiated) {
                    do {
                        if plugin.ownership == .dpkg {
                            guard let package = plugin.dpkgPackage else {
                                throw PluginInstallError.commandFailed("无法读取 DPKG Package Identifier")
                            }
                            try PluginUninstallationService().uninstallDPKGPackage(package.identifier)
                        } else {
                            try PluginUninstallationService().forceUninstallFiles(plugin)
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
                : "警告：将绕过未知/第三方来源判断，直接删除当前识别到的 dylib 和 plist 文件，不调用原安装器。此操作不可撤销。")
        }
        .alert("插件卸载", isPresented: $showingUninstallResult) {
            Button("好", role: .cancel) {}
        } message: { Text(uninstallMessage) }
        .task { await model.reload() }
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
        let isExecutableExclusive: Bool = {
            guard let app, let data = try? Data(contentsOf: app.bundleURL.appendingPathComponent("Info.plist")),
                  let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let executable = root["CFBundleExecutable"] as? String else { return false }
            return model.snapshot.exclusiveExecutableNames.contains(executable)
        }()
        let isExclusive = model.snapshot.exclusiveBundleIdentifiers.contains(bundleID) || isExecutableExclusive
        let isExtended = model.snapshot.extendedBundleIdentifiers.contains(bundleID)
        HStack(spacing: 8) {
            SharedApplicationRow(bundleIdentifier: bundleID,
                displayName: app?.displayName ?? bundleID,
                badges: (isExclusive ? ["独占关联"] : []) + (isExtended ? ["扩展关联"] : []) + (app == nil ? ["未安装"] : []))
            if isExtended && model.canManage {
                Button(role: .destructive) {
                    model.setExtended(false, bundleID: bundleID)
                    onChanged()
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("删除扩展关联")
            }
        }.padding(.vertical, 3)
    }
}
#endif
