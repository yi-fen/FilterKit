#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

@MainActor
private final class PluginListModel: ObservableObject {
    @Published private(set) var plugins: [PluginInventoryItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage = ""
    @Published private(set) var exclusiveApplicationIcons: [String: UIImage] = [:]
    @Published var searchText = ""

    var entries: [PluginInventoryListEntry] {
        let allEntries = PluginInventoryListEntry.makeEntries(from: plugins)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return allEntries }
        return allEntries.filter { entry in
            entry.displayName.localizedStandardContains(query)
                || entry.id.localizedStandardContains(query)
                || entry.author?.localizedStandardContains(query) == true
                || entry.components.contains { component in
                    component.displayName.localizedStandardContains(query)
                        || component.identifier.localizedStandardContains(query)
                        || component.author?.localizedStandardContains(query) == true
                }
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
            let iconEntries = PluginInventoryListEntry.makeEntries(from: plugins)
            Task { await loadExclusiveApplicationIcons(for: iconEntries) }
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Resolve all row icons with one LaunchServices scan, not one full app scan per row.
    private func loadExclusiveApplicationIcons(for entries: [PluginInventoryListEntry]) async {
        let inventory = ApplicationInventoryStore.shared
        await inventory.refresh()
        let applications = inventory.applications.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        let associationService = ApplicationPluginService()
        let scale = UIScreen.main.scale
        for entry in entries {
            if Task.isCancelled { return }
            for plugin in entry.components {
                guard let snapshot = try? associationService.associationSnapshot(for: plugin.fileReference) else { continue }
                let exclusiveIDs = Set(snapshot.exclusiveBundleIdentifiers)
                for app in applications {
                    let executable = Self.executableName(for: app)
                    let isExclusive = exclusiveIDs.contains(app.bundleIdentifier)
                        || (executable.map { snapshot.exclusiveExecutableNames.contains($0) } ?? false)
                    guard isExclusive else { continue }
                    let result = await Task.detached(priority: .utility) {
                        ApplicationIconResult(image: ApplicationIconProvider.icon(
                            bundleIdentifier: app.bundleIdentifier, scale: scale))
                    }.value
                    if let image = result.image {
                        exclusiveApplicationIcons[entry.id] = image
                        break
                    }
                }
                if exclusiveApplicationIcons[entry.id] != nil { break }
            }
        }
    }

    private static func executableName(for application: ApplicationDescriptor) -> String? {
        let url = application.bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        return root["CFBundleExecutable"] as? String
    }
}

public struct PluginsView: View {
    @StateObject private var model = PluginListModel()
    public init() {}

    public var body: some View {
        NavigationView {
            List {
                if model.entries.isEmpty {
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
                    ForEach(model.entries) { entry in
                        NavigationLink {
                            if let package = entry.dpkgPackage {
                                PluginPackageDetailView(entry: entry, package: package) { Task { await model.reload() } }
                            } else if let bundleID = entry.nativeGroupBundleIdentifier {
                                PluginNativeGroupDetailView(entry: entry, bundleIdentifier: bundleID) { Task { await model.reload() } }
                            } else if let plugin = entry.components.first {
                                PluginDetailView(plugin: plugin) { Task { await model.reload() } }
                            }
                        } label: {
                            PluginInventoryRow(entry: entry, exclusiveApplicationIcon: model.exclusiveApplicationIcons[entry.id])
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

@MainActor
private struct PluginInventoryRow: View {
    @ObservedObject private var inventory = ApplicationInventoryStore.shared
    let entry: PluginInventoryListEntry
    let exclusiveApplicationIcon: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let image = exclusiveApplicationIcon {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.title2).foregroundStyle(.tint)
                }
            }
            .frame(width: 44, height: 44)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                let groupApp = entry.nativeGroupBundleIdentifier.flatMap { id in
                    inventory.applications.first { $0.bundleIdentifier == id }
                }
                Text(groupApp?.displayName ?? entry.displayName).font(.body).foregroundStyle(.primary).lineLimit(1)
                HStack(spacing: 8) {
                    if let version = entry.version { Text("v\(version)") }
                    if entry.isDPKGPackage { Text("DPKG · \(entry.components.count) 个插件") }
                    else if entry.isNativeApplicationGroup { Text("独占关联插件组 · \(entry.components.count) 个插件") }
                    else { Text("FilterKit 文件管理") }
                }.font(.caption2).foregroundStyle(.tertiary)
                if let author = entry.author, !author.isEmpty {
                    Text(author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 5)
    }
}

@MainActor
private struct PluginNativeGroupDetailView: View {
    @ObservedObject private var inventory = ApplicationInventoryStore.shared
    let entry: PluginInventoryListEntry
    let bundleIdentifier: String
    let onChanged: () -> Void

    private var application: ApplicationDescriptor? {
        inventory.applications.first { $0.bundleIdentifier == bundleIdentifier }
    }

    var body: some View {
        List {
            Section("独占关联应用") {
                SharedApplicationRow(bundleIdentifier: bundleIdentifier,
                    displayName: application?.displayName ?? bundleIdentifier,
                    badges: application == nil ? ["未安装"] : ["独占关联"])
                Text(bundleIdentifier).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("插件组 · \(entry.components.count) 个组件") {
                ForEach(entry.components) { component in
                    NavigationLink {
                        PluginDetailView(plugin: component, onChanged: onChanged)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(component.displayName).foregroundStyle(.primary)
                            Text(component.identifier).font(.caption2).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(application?.displayName ?? bundleIdentifier)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PluginPackageDetailView: View {
    let entry: PluginInventoryListEntry
    let package: DPKGPackageMetadata
    let onChanged: () -> Void
    @State private var showingUninstallConfirmation = false
    @State private var showingResult = false
    @State private var resultMessage = ""

    var body: some View {
        List {
            Section("软件包信息") {
                detailValue("名称", package.name ?? entry.displayName)
                detailValue("Package ID", package.identifier)
                if let version = package.version { detailValue("版本", version) }
                if let author = package.author { detailValue("作者", author) }
                detailValue("插件组件", "\(entry.components.count)")
            }
            Section("插件组件") {
                ForEach(entry.components) { component in
                    NavigationLink {
                        PluginDetailView(plugin: component, showsUninstall: false, onChanged: onChanged)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(component.displayName).foregroundStyle(.primary)
                            HStack(spacing: 8) {
                                if let version = component.version { Text("v\(version)") }
                                if let author = component.author { Text(author) }
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }
                }
            }
            Section("软件包卸载") {
                Button(role: .destructive) { showingUninstallConfirmation = true } label: {
                    Label("卸载整个 DPKG 软件包", systemImage: "trash")
                }
                Text("将按 Package Identifier 卸载整个软件包；其中所有插件组件都会一起移除。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(entry.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("卸载整个 DPKG 软件包？", isPresented: $showingUninstallConfirmation, titleVisibility: .visible) {
            Button("确认卸载软件包", role: .destructive) {
                let packageIdentifier = package.identifier
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try PluginUninstallationService().uninstallDPKGPackage(packageIdentifier)
                        }.value
                        resultMessage = "DPKG 软件包卸载操作已完成。"
                        showingResult = true
                        onChanged()
                    } catch {
                        resultMessage = error.localizedDescription
                        showingResult = true
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("FilterKit 将调用 DPKG 卸载 \(package.identifier)，不会单独删除某个 dylib。")
        }
        .alert("软件包卸载", isPresented: $showingResult) {
            Button("好", role: .cancel) {}
        } message: { Text(resultMessage) }
    }

    private func detailValue(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).multilineTextAlignment(.trailing) }
    }
}

@MainActor
private final class PluginDetailModel: ObservableObject {
    @Published private(set) var snapshot = PluginAssociationSnapshot(exclusiveBundleIdentifiers: [], extendedBundleIdentifiers: [])
    @Published private(set) var applications: [ApplicationDescriptor] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage = ""
    @Published private(set) var canEditAssociations = false
    @Published private(set) var hasOrdinaryUserApplicationAssociation = false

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
            hasOrdinaryUserApplicationAssociation = scan.applications.contains { app in
                guard app.kind == .user else { return false }
                if currentSnapshot.allBundleIdentifiers.contains(app.bundleIdentifier) { return true }
                return currentSnapshot.exclusiveExecutableNames.contains(executableName(for: app) ?? "")
            }
            // Association policy is independent from package ownership. DPKG keeps
            // package-scoped install/upgrade/uninstall while FilterKit manages overrides.
            canEditAssociations = hasOrdinaryUserApplicationAssociation
            errorMessage = ""
        } catch {
            hasOrdinaryUserApplicationAssociation = false
            canEditAssociations = false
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
        guard canEditAssociations,
              let app = applications.first(where: { $0.bundleIdentifier == bundleID && $0.kind == .user }) else { return }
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
    let showsUninstall: Bool
    let onChanged: () -> Void
    @StateObject private var model: PluginDetailModel
    @State private var showingApplicationPicker = false
    @State private var applicationSearch = ""
    @State private var showingUninstallConfirmation = false
    @State private var uninstallMessage = ""
    @State private var showingUninstallResult = false

    init(plugin: PluginInventoryItem, showsUninstall: Bool = true, onChanged: @escaping () -> Void) {
        self.plugin = plugin
        self.showsUninstall = showsUninstall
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
                if model.canEditAssociations {
                    Button {
                        applicationSearch = ""
                        showingApplicationPicker = true
                    } label: {
                        Label("添加扩展关联", systemImage: "plus.circle")
                    }
                } else if plugin.ownership != .dpkg {
                    Text("没有关联到已安装的普通用户应用，当前非 DPKG 插件只读。关联到系统应用不具备可写权限。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("关联应用") } footer: {
                Text("独占关联来自插件原始 plist；扩展关联由 FilterKit 单独记录。")
            }

            if showsUninstall {
                Section("插件卸载") {
                    if plugin.ownership == .dpkg, plugin.dpkgPackage != nil {
                        Button(role: .destructive) { showingUninstallConfirmation = true } label: {
                            Label("卸载 DPKG 软件包", systemImage: "trash")
                        }
                        Text("DPKG 按 Package Identifier 卸载整个软件包，同包其他插件组件也会一起移除。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if PluginUninstallationService.canUninstall(plugin,
                        hasOrdinaryUserApplicationAssociation: model.hasOrdinaryUserApplicationAssociation) {
                        Button(role: .destructive) { showingUninstallConfirmation = true } label: {
                            Label("强制卸载插件文件", systemImage: "trash")
                        }
                        Text("未能确认该插件属于哪个 DPKG 软件包。确认后将直接删除当前插件对应的 dylib 和 plist。")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Text("没有关联到普通用户应用，当前非 DPKG 插件只读，不能修改关联或卸载。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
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
            if isExtended && model.canEditAssociations {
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
