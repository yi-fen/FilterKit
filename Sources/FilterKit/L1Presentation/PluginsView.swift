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
                            PluginEntryDetailView(entry: entry) { Task { await model.reload() } }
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
private struct PluginEntryDetailView: View {
    let entry: PluginInventoryListEntry
    let onChanged: () -> Void
    @State private var showingUninstallConfirmation = false
    @State private var showingResult = false
    @State private var resultMessage = ""
    @State private var canUninstallEntry = false

    var body: some View {
        List {
            if let package = entry.dpkgPackage {
                Section("软件包信息") {
                    detailValue("名称", package.name ?? entry.displayName)
                    detailValue("Package ID", package.identifier)
                    if let version = package.version { detailValue("版本", version) }
                    if let author = package.author { detailValue("作者", author) }
                }
            }
            Section("插件信息 · 共 \(entry.components.count) 个组件") {
                ForEach(entry.components) { component in
                    PluginComponentManagementCard(plugin: component, onChanged: onChanged)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                }
            }
            Section {
                Button(role: .destructive) { showingUninstallConfirmation = true } label: {
                    Label("卸载插件", systemImage: "trash")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .disabled(entry.components.isEmpty || !canUninstallEntry)
                Text(entry.dpkgPackage != nil
                     ? "将通过 DPKG 卸载整个软件包及其全部插件组件。"
                     : "将一次性卸载此列表条目中的全部 Native 插件组件及对应 plist。")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("插件卸载") }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(entry.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(entry.dpkgPackage != nil ? "卸载整个 DPKG 软件包？" : "卸载此插件条目的全部组件？",
            isPresented: $showingUninstallConfirmation, titleVisibility: .visible) {
            Button("确认卸载", role: .destructive) {
                Task {
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try PluginUninstallationService().uninstall(entry)
                        }.value
                        resultMessage = "卸载操作已完成。"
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
            Text(entry.dpkgPackage != nil
                 ? "按 Package ID \(entry.dpkgPackage!.identifier) 整包卸载。"
                 : "将删除当前条目下的全部 dylib 和 plist，不会逐个卸载。")
        }
        .alert("插件卸载", isPresented: $showingResult) {
            Button("好", role: .cancel) {}
        } message: { Text(resultMessage) }
        .task { await refreshUninstallPermission() }
    }

    private func refreshUninstallPermission() async {
        if entry.dpkgPackage != nil { canUninstallEntry = true; return }
        let components = entry.components
        canUninstallEntry = await Task.detached(priority: .userInitiated) {
            do {
                let scan = try await LaunchServicesApplicationProvider().discoverApplications()
                let applications = scan.applications
                let service = ApplicationPluginService()
                for component in components {
                    let snapshot = try service.associationSnapshot(for: component.fileReference)
                    let executableNames = snapshot.exclusiveExecutableNames
                    let hasOrdinaryAssociation = applications.contains { app in
                        guard app.kind == .user else { return false }
                        if snapshot.allBundleIdentifiers.contains(app.bundleIdentifier) { return true }
                        let infoURL = app.bundleURL.appendingPathComponent("Info.plist")
                        guard let data = try? Data(contentsOf: infoURL),
                              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                              let executable = root["CFBundleExecutable"] as? String else { return false }
                        return executableNames.contains(executable)
                    }
                    if !hasOrdinaryAssociation { return false }
                }
                return !components.isEmpty
            } catch { return false }
        }.value
    }

    private func detailValue(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(value).multilineTextAlignment(.trailing).textSelection(.enabled) }
    }
}

@MainActor
private struct PluginComponentManagementCard: View {
    let plugin: PluginInventoryItem
    let onChanged: () -> Void
    @StateObject private var model: PluginDetailModel
    @State private var showingPicker = false
    @State private var searchText = ""

    init(plugin: PluginInventoryItem, onChanged: @escaping () -> Void) {
        self.plugin = plugin
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: PluginDetailModel(plugin: plugin))
    }

    private var candidates: [ApplicationDescriptor] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.applications.filter { app in
            app.kind == .user && !model.allAssociatedBundleIDs.contains(app.bundleIdentifier)
                && (query.isEmpty || app.displayName.localizedStandardContains(query)
                    || app.bundleIdentifier.localizedStandardContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(plugin.dylibURL.lastPathComponent).font(.headline).textSelection(.enabled)
            if let version = plugin.version { Label("版本：\(version)", systemImage: "tag").font(.caption).foregroundStyle(.secondary) }
            if let author = plugin.author { Label("作者：\(author)", systemImage: "person").font(.caption).foregroundStyle(.secondary) }
            if model.allAssociatedBundleIDs.isEmpty {
                Text("暂无关联应用").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(model.allAssociatedBundleIDs, id: \.self) { bundleID in
                    let app = model.applications.first { $0.bundleIdentifier == bundleID }
                    HStack {
                        SharedApplicationRow(bundleIdentifier: bundleID, displayName: app?.displayName ?? bundleID,
                            badges: (model.snapshot.exclusiveBundleIdentifiers.contains(bundleID) ? ["独占关联"] : [])
                                + (model.snapshot.extendedBundleIdentifiers.contains(bundleID) ? ["扩展关联"] : [])
                                + (app == nil ? ["未安装"] : []))
                        Spacer()
                        if model.snapshot.extendedBundleIdentifiers.contains(bundleID), model.canEditAssociations {
                            Button(role: .destructive) {
                                model.setExtended(false, bundleID: bundleID); onChanged()
                            } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            if model.canEditAssociations {
                Button { searchText = ""; showingPicker = true } label: {
                    Label("添加扩展关联", systemImage: "plus.circle")
                }
                .font(.subheadline)
            } else {
                Text("关联到普通用户应用后可管理扩展关联。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.errorMessage.isEmpty {
                Text(model.errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .task { await model.reload() }
        .sheet(isPresented: $showingPicker) {
            NavigationView {
                List(candidates) { app in
                    Button {
                        model.setExtended(true, bundleID: app.bundleIdentifier)
                        showingPicker = false
                        onChanged()
                    } label: {
                        SharedApplicationRow(bundleIdentifier: app.bundleIdentifier, displayName: app.displayName,
                            trailingSystemImage: "plus.circle")
                    }
                }
                .searchable(text: $searchText, prompt: "搜索普通应用")
                .navigationTitle("添加扩展关联")
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("完成") { showingPicker = false } } }
            }
        }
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


#endif
