#if canImport(SwiftUI)
import SwiftUI
import UIKit
import ObjectiveC.runtime
import FilterKitCore

@main
struct FilterKitApp: App {
    @StateObject private var store = FilterKitAppStore()
    var body: some Scene {
        WindowGroup { FilterKitRootView().environmentObject(store) }
    }
}

@MainActor
final class FilterKitAppStore: ObservableObject {
    @Published private(set) var applications: [InstalledApplication] = []
    @Published private(set) var plugins: [Plugin] = []
    @Published private(set) var sources: [PluginSource] = []
    @Published private(set) var relationControls: [PluginApplicationControl] = []
    @Published var statusMessage: String?
    @Published var inventoryWarnings: [String] = []
    @Published var lastInventoryResult: InventoryReconciliationResult?
    private var hasAttemptedInitialInventoryScan = false

    private let runtimeController = FilterPlistRuntimeController()
    private let appRepository: ApplicationRepository
    private let pluginRepository: PluginRepository
    private let sourceRepository: PluginSourceRepository
    private let relationControlRepository: PluginApplicationControlRepository
    private let relationControlService: PluginRelationControlService
    private let relationLifecycleService: PluginRelationLifecycleService

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FilterKit", isDirectory: true)
        appRepository = ApplicationRepository(fileURL: base.appendingPathComponent("applications.json"))
        pluginRepository = PluginRepository(fileURL: base.appendingPathComponent("plugins.json"))
        sourceRepository = PluginSourceRepository(fileURL: base.appendingPathComponent("sources.json"))
        let controls = PluginApplicationControlRepository(fileURL: base.appendingPathComponent("plugin-app-controls.json"))
        relationControlRepository = controls
        relationControlService = PluginRelationControlService(plugins: pluginRepository, controls: controls)
        relationLifecycleService = PluginRelationLifecycleService(plugins: pluginRepository, applications: appRepository, controls: controls)
        Task { await reload() }
    }

    func reload() async {
        do {
            async let apps = appRepository.all()
            async let installedPlugins = pluginRepository.all()
            async let configuredSources = sourceRepository.all()
            async let controls = relationControlRepository.all()
            applications = try await apps.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            plugins = try await installedPlugins.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            sources = try await configuredSources.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            relationControls = try await controls
        } catch { statusMessage = "读取数据失败：\(error.localizedDescription)" }
    }

    func ensureInitialInventoryScan() async {
        guard !hasAttemptedInitialInventoryScan else { return }
        hasAttemptedInitialInventoryScan = true
        await scanDeviceInventory()
    }

    func scanDeviceInventory() async {
        let context = JailbreakPathContextFactory(
            rootHideJBRoot: { RuntimeJailbreakPathProviders.rootHideJBRoot() },
            librootJBRoot: { RuntimeJailbreakPathProviders.librootJBRoot() }
        ).make()
        let report = DeviceInventoryService().scan(layout: InventoryPathLayout(context: context))
        inventoryWarnings = report.warnings
        do {
            let result = try await InventoryReconciliationService().apply(
                report, applications: appRepository, plugins: pluginRepository)
            lastInventoryResult = result
            await reload()
            statusMessage = "库存扫描完成：APP \(result.discoveredApplications) 个，DPKG 插件包 \(result.discoveredPackages) 个，独立 dylib 插件 \(result.discoveredStandalonePlugins) 个。"
                + ((report.applicationScanComplete && report.packageScanComplete && report.injectionScanComplete) ? "" : " 部分扫描目录不可用，未据此删除历史库存。")
        } catch { statusMessage = "库存扫描结果保存失败：\(error.localizedDescription)" }
    }

    func addApplication(name: String, bundleID: String) async {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validBundleID(id), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            statusMessage = "应用名称或 Bundle ID 格式无效。"; return
        }
        do { try await appRepository.upsert(.init(bundleIdentifier: id, displayName: name)); await reload() }
        catch { statusMessage = error.localizedDescription }
    }

    func relationEnabled(plugin: Plugin, application: InstalledApplication) -> Bool {
        let key = PluginApplicationControl.key(pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier)
        return relationControls.first(where: { $0.id == key })?.isEnabled ?? true
    }

    func setRelationEnabled(_ enabled: Bool, plugin: Plugin, application: InstalledApplication) async {
        do {
            var controls = try await relationControlRepository.all()
            let key = PluginApplicationControl.key(pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier)
            if let index = controls.firstIndex(where: { $0.id == key }) {
                controls[index].isEnabled = enabled
            } else {
                controls.append(.init(pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier, isEnabled: enabled))
            }
            try runtimeController.synchronizeRelations(plugin: plugin, controls: controls)
            try await relationControlService.setEnabled(enabled, pluginID: plugin.id, bundleIdentifier: application.bundleIdentifier)
            await reload()
            statusMessage = "已更新该 APP 的插件过滤规则。请完全退出并重新打开目标 APP 后生效。"
        } catch { statusMessage = "未能安全修改注入规则，开关未生效：\(error.localizedDescription)" }
    }

    func addPlugin(name: String, bundleID: String) async {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanID.isEmpty || Self.validBundleID(cleanID) else {
            statusMessage = "插件名称不能为空，Bundle ID 必须是有效标识符。"; return
        }
        do { try await pluginRepository.upsert(.init(name: cleanName, bundleIdentifier: cleanID.isEmpty ? nil : cleanID)); await reload() }
        catch { statusMessage = error.localizedDescription }
    }

    func setPluginEnabled(_ enabled: Bool, plugin: Plugin) async {
        do {
            try runtimeController.setPluginEnabled(enabled, plugin: plugin)
            var updated = plugin; updated.isGloballyEnabled = enabled
            try await pluginRepository.upsert(updated)
            await reload()
            statusMessage = enabled
                ? "已恢复插件 Filter Plist。请完全退出并重新打开目标 APP 后生效。"
                : "已停用该插件的 Filter Plist。请完全退出并重新打开目标 APP 后生效。"
        } catch { statusMessage = "插件运行状态未改变：\(error.localizedDescription)" }
    }

    func addExtendedRelation(_ bundleID: String, to plugin: Plugin) async {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validBundleID(id) else { statusMessage = "Bundle ID 格式无效。"; return }
        var updated = plugin; updated.extendedBundleIdentifiers.insert(id)
        do {
            let controls = try await relationControlRepository.all()
            try runtimeController.synchronizeRelations(plugin: updated, controls: controls)
            try await relationLifecycleService.replaceExtendedRelations(pluginID: plugin.id, with: updated.extendedBundleIdentifiers)
            await reload()
            statusMessage = "扩展关联已写入 Filter Plist。请重新打开目标 APP 后生效。"
        } catch { statusMessage = "扩展关联未能安全写入：\(error.localizedDescription)" }
    }

    func removeExtendedRelation(_ bundleID: String, from plugin: Plugin) async {
        var updated = plugin; updated.extendedBundleIdentifiers.remove(bundleID)
        do {
            let controls = try await relationControlRepository.all()
            try runtimeController.synchronizeRelations(plugin: updated, controls: controls)
            try await relationLifecycleService.replaceExtendedRelations(pluginID: plugin.id, with: updated.extendedBundleIdentifiers)
            await reload()
            statusMessage = "扩展关联已从 Filter Plist 中移除。请重新打开目标 APP 后生效。"
        }
        catch { statusMessage = error.localizedDescription }
    }

    func addSource(name: String, urlString: String) async {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, let url = URL(string: urlString), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            statusMessage = "请输入名称及有效的 HTTP(S) 软件源地址。"; return
        }
        do { try await sourceRepository.upsert(.init(name: cleanName, baseURL: url)); await reload() }
        catch { statusMessage = error.localizedDescription }
    }

    func setSourceEnabled(_ enabled: Bool, source: PluginSource) async {
        var updated = source; updated.isEnabled = enabled
        do { try await sourceRepository.upsert(updated); await reload() }
        catch { statusMessage = error.localizedDescription }
    }

    func deleteSource(_ source: PluginSource) async {
        do { try await sourceRepository.remove(id: source.id); await reload() }
        catch { statusMessage = error.localizedDescription }
    }

    func deletePlugin(_ plugin: Plugin) async {
        do {
            try await relationLifecycleService.removePluginRecord(id: plugin.id)
            await reload()
        } catch { statusMessage = error.localizedDescription }
    }

    private static func validBundleID(_ value: String) -> Bool {
        ApplicationBundleScanner.validBundleIdentifier(value)
    }
}

struct FilterKitRootView: View {
    @EnvironmentObject private var store: FilterKitAppStore
    var body: some View {
        TabView {
            NavigationView { ApplicationsScreen() }.tabItem { Label("应用", systemImage: "square.grid.2x2") }
            NavigationView { PluginsScreen() }.tabItem { Label("插件", systemImage: "puzzlepiece.extension") }
            NavigationView { SourcesScreen() }.tabItem { Label("插件源", systemImage: "shippingbox") }
            NavigationView { SettingsScreen() }.tabItem { Label("设置", systemImage: "gearshape") }
        }
        .alert("FilterKit", isPresented: Binding(get: { store.statusMessage != nil }, set: { if !$0 { store.statusMessage = nil } })) {
            Button("好", role: .cancel) { store.statusMessage = nil }
        } message: { Text(store.statusMessage ?? "") }
    }
}

struct ApplicationsScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @State private var search = ""
    @State private var showingAdd = false
    @AppStorage("showSystemApplications") private var showSystemApplications = false
    private var visible: [InstalledApplication] {
        store.applications.filter { (showSystemApplications || !$0.isSystemApplication)
            && (search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search) || $0.bundleIdentifier.localizedCaseInsensitiveContains(search)) }
    }
    var body: some View {
        List {
            if visible.isEmpty { EmptyStateView(title: "暂无应用记录", symbol: "square.grid.2x2", message: "可手动添加，或点击右上角云刷新按钮扫描设备 APP 安装目录。") }
            ForEach(visible) { app in
                NavigationLink {
                    ApplicationDetailScreen(application: app)
                } label: {
                    HStack(spacing: 12) {
                        ApplicationIconView(application: app, size: 42)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.displayName).font(.body)
                            Text(app.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                            Text("关联插件：\(PluginRelationQuery.plugins(for: app, from: store.plugins).count)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("应用")
        .searchable(text: $search, prompt: "搜索应用名称或 Bundle ID")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { Task { await store.scanDeviceInventory() } } label: { Image(systemName: "arrow.clockwise") }
                Button { showingAdd = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showingAdd) { AddApplicationSheet() }
        .onAppear { Task { await store.ensureInitialInventoryScan() } }
        .refreshable { await store.scanDeviceInventory() }
    }
}

struct ApplicationDetailScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    let application: InstalledApplication
    private var current: InstalledApplication { store.applications.first(where: { $0.bundleIdentifier.caseInsensitiveCompare(application.bundleIdentifier) == .orderedSame }) ?? application }
    private var associated: [Plugin] { PluginRelationQuery.plugins(for: current, from: store.plugins) }
    var body: some View {
        List {
            Section("应用信息") {
                KeyValueRow(title: "名称", value: current.displayName)
                KeyValueRow(title: "Bundle ID", value: current.bundleIdentifier)
                if let version = current.shortVersion { KeyValueRow(title: "应用版本", value: version) }
                if let build = current.version { KeyValueRow(title: "构建版本", value: build) }
                if let path = current.bundleURL { KeyValueRow(title: "安装路径", value: path) }
                KeyValueRow(title: "应用类型", value: current.isSystemApplication ? "系统应用" : (current.isJailbreakApplication ? "越狱应用" : "用户应用"))
            }
            Section("关联插件 · \(associated.count)") {
                if associated.isEmpty { Text("没有发现关联插件").foregroundStyle(.secondary) }
                ForEach(associated) { plugin in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(plugin.name)
                            }
                            Spacer()
                            Toggle("此 APP 中允许运行", isOn: Binding(
                                get: { store.relationEnabled(plugin: plugin, application: current) },
                                set: { value in Task { await store.setRelationEnabled(value, plugin: plugin, application: current) } }
                            )).labelsHidden()
                        }
                        Text("仅控制该插件在当前 APP 中是否注入，不改变插件页面的全局运行开关。")
                            .font(.caption2).foregroundStyle(.secondary)
                        let origins = OriginalFilterRelationParser.relationsBestEffort(for: plugin).filter { $0.bundleIdentifier.caseInsensitiveCompare(current.bundleIdentifier) == .orderedSame }.map(\.origin)
                        Text(origins.map { $0 == .originalPlist ? "原始 Plist 关联" : "扩展关联" }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(current.displayName).navigationBarTitleDisplayMode(.inline)
    }
}

struct PluginsScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @State private var showingAdd = false
    @State private var search = ""
    private var visible: [Plugin] { store.plugins.filter { $0.isInstalled && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || ($0.bundleIdentifier?.localizedCaseInsensitiveContains(search) ?? false) || ($0.packageIdentifier?.localizedCaseInsensitiveContains(search) ?? false)) } }
    var body: some View {
        List {
            if visible.isEmpty { EmptyStateView(title: "暂无插件记录", symbol: "puzzlepiece.extension", message: "点击右上角云刷新按钮扫描已安装 DPKG 软件包及其 dylib / Filter Plist 组件。") }
            ForEach(visible) { plugin in
                NavigationLink { PluginDetailScreen(plugin: plugin) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text(plugin.name); Spacer(); Text(plugin.isGloballyEnabled ? "运行" : "已停用").font(.caption).foregroundStyle(plugin.isGloballyEnabled ? .green : .secondary) }
                        Text(plugin.packageIdentifier ?? plugin.bundleIdentifier ?? "独立文件插件").font(.caption).foregroundStyle(.secondary)
                        if plugin.packageIdentifier != nil { Text("DPKG 软件包 · \(plugin.components.count) 个组件").font(.caption2).foregroundStyle(.secondary) }
                        let relatedApps = PluginRelationQuery.applications(for: plugin, from: store.applications)
                        HStack(spacing: 8) {
                            ForEach(relatedApps.prefix(6)) { app in
                                HStack(spacing: 4) {
                                    ApplicationIconView(application: app, size: 24)
                                    Text(app.displayName).font(.caption2).lineLimit(1)
                                }
                            }
                            if relatedApps.count > 6 { Text("+\(relatedApps.count - 6)").font(.caption2).foregroundStyle(.secondary) }
                            if relatedApps.isEmpty { Text("尚无已发现的目标 APP").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
                .swipeActions { Button(plugin.isGloballyEnabled ? "关闭运行" : "允许运行") { Task { await store.setPluginEnabled(!plugin.isGloballyEnabled, plugin: plugin) } }.tint(plugin.isGloballyEnabled ? .orange : .green) }
            }
        }
        .navigationTitle("插件")
        .searchable(text: $search, prompt: "搜索插件名称或标识")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { Task { await store.scanDeviceInventory() } } label: { Image(systemName: "arrow.clockwise") }
                Button { showingAdd = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showingAdd) { AddPluginSheet() }
        .onAppear { Task { await store.ensureInitialInventoryScan() } }
        .refreshable { await store.scanDeviceInventory() }
    }
}

struct PluginDetailScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    let plugin: Plugin
    @State private var newBundleID = ""
    @State private var showingDelete = false
    private var current: Plugin { store.plugins.first(where: { $0.id == plugin.id }) ?? plugin }
    private var originalIDs: [String] {
        OriginalFilterRelationParser.relationsBestEffort(for: current)
            .filter { $0.origin == .originalPlist }.map(\.bundleIdentifier).sorted()
    }
    var body: some View {
        List {
            Section("插件控制") {
                KeyValueRow(title: "插件名称", value: current.name)
                if let packageID = current.packageIdentifier { KeyValueRow(title: "DPKG 包名", value: packageID) }
                if let packageStatus = current.packageStatus { KeyValueRow(title: "DPKG 状态", value: packageStatus) }
                if let maintainer = current.packageMaintainer { KeyValueRow(title: "维护者", value: maintainer) }
                if let ownership = current.ownership { KeyValueRow(title: "文件归属", value: ownership.rawValue) }
                KeyValueRow(title: "库存状态", value: current.isReadyForInjection ? "组件可用" : "暂不可注入")
                if let version = current.packageVersion { KeyValueRow(title: "软件包版本", value: version) }
                Toggle("插件全局允许运行", isOn: Binding(get: { current.isGloballyEnabled }, set: { value in Task { await store.setPluginEnabled(value, plugin: current) } }))
                Text("关闭会临时移出该插件的 Filter Plist；重新开启会恢复。已运行中的 APP 不会被强制结束，需退出后重新打开。若 Plist 结构不支持安全修改，操作会失败且开关保持原值。").font(.caption).foregroundStyle(.secondary)
            }
            Section(current.packageIdentifier == nil ? "插件文件组件" : "DPKG 软件包组件") {
                if current.components.isEmpty { Text("尚无自动发现的组件").foregroundStyle(.secondary) }
                ForEach(current.components) { component in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(component.fileName).font(.footnote)
                        Text(component.kind.rawValue + " · " + component.presence.rawValue + " · " + component.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            Section("原始 Plist 关联 · 只读") {
                if originalIDs.isEmpty { Text("没有读取到 Filter.Bundles 原始关联").foregroundStyle(.secondary) }
                ForEach(originalIDs, id: \.self) { Text($0).font(.footnote).textSelection(.enabled) }
            }
            Section("扩展关联 · 用户管理") {
                ForEach(current.extendedBundleIdentifiers.sorted(), id: \.self) { id in
                    HStack { Text(id).font(.footnote); Spacer(); Button(role: .destructive) { Task { await store.removeExtendedRelation(id, from: current) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless) }
                }
                HStack {
                    TextField("新增 Bundle ID", text: $newBundleID).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("添加") { let id = newBundleID; newBundleID = ""; Task { await store.addExtendedRelation(id, to: current) } }.disabled(newBundleID.isEmpty)
                }
                Text("扩展关联独立保存，不写回或覆盖原始 Plist。").font(.caption).foregroundStyle(.secondary)
            }
            Section("关联 APP") {
                let apps = PluginRelationQuery.applications(for: current, from: store.applications)
                if apps.isEmpty { Text("当前没有匹配到已登记 APP").foregroundStyle(.secondary) }
                ForEach(apps) { app in
                    HStack(spacing: 10) {
                        ApplicationIconView(application: app, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.displayName).font(.footnote)
                            Text(app.bundleIdentifier).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section { Button("移除本地插件记录", role: .destructive) { showingDelete = true } }
        }
        .navigationTitle(current.name).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("移除插件记录？", isPresented: $showingDelete, titleVisibility: .visible) {
            Button("移除记录", role: .destructive) { Task { await store.deletePlugin(current) } }
        } message: { Text("当前版本只移除 FilterKit 中的插件记录及关联开关；不会卸载设备上的 DEB/dylib 文件。真实软件包卸载尚未接入。") }
    }
}

struct SourcesScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @State private var showingAdd = false
    var body: some View {
        List {
            if store.sources.isEmpty { EmptyStateView(title: "暂无插件源", symbol: "shippingbox", message: "添加软件源地址以建立本地源配置。当前不执行刷新或安装。") }
            ForEach(store.sources) { source in
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Text(source.name); Spacer(); Toggle("启用", isOn: Binding(get: { source.isEnabled }, set: { value in Task { await store.setSourceEnabled(value, source: source) } })).labelsHidden() }
                    Text(source.baseURL.absoluteString).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                .swipeActions { Button("删除", role: .destructive) { Task { await store.deleteSource(source) } } }
            }
        }
        .navigationTitle("插件源")
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button { showingAdd = true } label: { Image(systemName: "plus") } } }
        .sheet(isPresented: $showingAdd) { AddSourceSheet() }
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @AppStorage("showSystemApplications") private var showSystemApplications = false
    private let pathContext = JailbreakPathContextFactory(
        rootHideJBRoot: { RuntimeJailbreakPathProviders.rootHideJBRoot() },
        librootJBRoot: { RuntimeJailbreakPathProviders.librootJBRoot() },
        executableJBRoot: { RuntimeJailbreakPathProviders.executableAdjacentJBRoot() }
    ).make()
    private var environment: EnvironmentDetectionResult {
        FilesystemEnvironmentDetector(
            rootProvider: { pathContext.origin == .fixedVarJB || pathContext.origin == .librootJBRootAPI ? pathContext.jailbreakRoot?.path : nil },
            rootHideRootProvider: { pathContext.origin == .rootHideJBRootAPI ? pathContext.jailbreakRoot?.path : nil },
            executableJBRootProvider: { pathContext.origin == .executableJBRootLink ? pathContext.jailbreakRoot?.path : nil }
        ).detect()
    }
    var body: some View {
        List {
            Section("版本") { KeyValueRow(title: "FilterKit", value: "3.0"); KeyValueRow(title: "构建版本", value: FilterKitVersion.build) }
            Section("应用显示") {
                Toggle("显示系统应用", isOn: $showSystemApplications)
                Text("默认关闭。关闭时仅隐藏系统应用，不删除扫描数据，也不修改任何插件关联或开关。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("库存扫描") {
                Text("应用页或插件页右上角的云刷新按钮会执行只读库存扫描。DPKG 包是插件库存身份，dylib、Filter Plist、Framework 等作为该包的组件归组。")
                    .font(.caption).foregroundStyle(.secondary)
                if let result = store.lastInventoryResult {
                    KeyValueRow(title: "最近扫描", value: "APP \(result.discoveredApplications) · DPKG \(result.discoveredPackages) · 独立 dylib \(result.discoveredStandalonePlugins)")
                }
                ForEach(store.inventoryWarnings, id: \.self) { warning in
                    Text(warning).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Section("越狱环境") {
                KeyValueRow(title: "识别结果", value: environment.environment.rawValue)
                ForEach(environment.evidence, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                Text("RootHide 通过官方 jbroot() API；Rootless 通过 libroot / 完整 /var/jb 布局。若运行时 API 未链接或权限不足，将保留 Unknown，不猜测随机路径。").font(.caption).foregroundStyle(.secondary)
            }
            Section("维护") { Text("本版本的删除操作仅管理 FilterKit 本地记录，不会直接删除系统插件文件或修改注入配置。") }
        }
        .navigationTitle("设置")
    }
}

private struct AddApplicationSheet: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""; @State private var bundleID = ""
    var body: some View { NavigationView { Form { TextField("应用名称", text: $name); TextField("Bundle ID", text: $bundleID).textInputAutocapitalization(.never).autocorrectionDisabled() }
        .navigationTitle("添加应用").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await store.addApplication(name: name, bundleID: bundleID); dismiss() } }.disabled(name.isEmpty || bundleID.isEmpty) } } } }
}

private struct AddPluginSheet: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""; @State private var bundleID = ""
    var body: some View { NavigationView { Form { TextField("插件名称", text: $name); TextField("插件标识（可选）", text: $bundleID).textInputAutocapitalization(.never).autocorrectionDisabled() }
        .navigationTitle("添加插件记录").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await store.addPlugin(name: name, bundleID: bundleID); dismiss() } }.disabled(name.isEmpty) } } } }
}

private struct AddSourceSheet: View {
    @EnvironmentObject private var store: FilterKitAppStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""; @State private var url = ""
    var body: some View { NavigationView { Form { TextField("源名称", text: $name); TextField("https://example.com/", text: $url).textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled() }
        .navigationTitle("添加插件源").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await store.addSource(name: name, urlString: url); dismiss() } }.disabled(name.isEmpty || url.isEmpty) } } } }
}

private enum ApplicationIconProvider {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()

    static func icon(bundleIdentifier: String, scale: CGFloat) -> UIImage? {
        let key = "\(bundleIdentifier.lowercased())|\(Int(scale * 100))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        // Same runtime-checked SpringBoard icon selector used by the historical FilterKit
        // ApplicationIconProvider (adapted from the TrollFools-oriented implementation).
        let selector = NSSelectorFromString("_applicationIconImageForBundleIdentifier:format:scale:")
        guard let method = class_getClassMethod(UIImage.self, selector) else { return nil }
        typealias IconFunction = @convention(c) (AnyClass, Selector, NSString, Int32, CGFloat) -> UIImage?
        let function = unsafeBitCast(method_getImplementation(method), to: IconFunction.self)
        guard let image = function(UIImage.self, selector, bundleIdentifier as NSString, 0, scale) else { return nil }
        let cost = max(Int(image.size.width * image.scale * image.size.height * image.scale * 4), 1)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

struct ApplicationIconView: View {
    let application: InstalledApplication
    var size: CGFloat = 36

    var body: some View {
        Group {
            if let image = Self.loadImage(application: application) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app.fill").resizable().scaledToFit().padding(size * 0.2)
                    .foregroundStyle(.secondary).background(Color.secondary.opacity(0.12))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }

    private static func loadImage(application: InstalledApplication) -> UIImage? {
        if let cached = ApplicationIconProvider.icon(bundleIdentifier: application.bundleIdentifier, scale: UIScreen.main.scale) {
            return cached
        }
        guard let path = application.bundleURL else { return nil }
        let bundle = URL(fileURLWithPath: path, isDirectory: true)
        guard let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any] else { return nil }
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
               let files = primary["CFBundleIconFiles"] as? [String] { names.append(contentsOf: files.reversed()) }
        }
        if let legacy = info["CFBundleIconFiles"] as? [String] { names.append(contentsOf: legacy.reversed()) }
        for name in names {
            for candidate in [name, name + "@3x", name + "@2x"] {
                for ext in ["png", "jpg", "jpeg"] {
                    let file = bundle.appendingPathComponent(candidate).appendingPathExtension(ext)
                    if let image = UIImage(contentsOfFile: file.path) { return image }
                }
            }
        }
        return nil
    }
}

struct EmptyStateView: View {
    let title: String
    let symbol: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 36)
    }
}

private struct KeyValueRow: View {
    let title: String
    let value: String
    var body: some View { HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled) } }
}
#endif
