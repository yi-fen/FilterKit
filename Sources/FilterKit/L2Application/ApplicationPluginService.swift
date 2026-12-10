import Foundation

/// One authoritative association resolver for Applications and Plugins.
/// Original Filter.Bundles entries are read-only exclusive associations;
/// FilterKit extension associations are stored separately and merged into the
/// effective ElleKit Filter.Bundles configuration for FilterKit-managed files.
public struct ApplicationPluginService {
    private struct OverrideRecord: Codable, Sendable {
        var originalPlist: Data
        var disabledBundleIdentifiers: Set<String>
        var disabledExecutableNames: Set<String>
        var extendedBundleIdentifiers: Set<String>

        private enum CodingKeys: String, CodingKey {
            case originalPlist, disabledBundleIdentifiers, disabledExecutableNames, extendedBundleIdentifiers
        }

        init(originalPlist: Data, disabledBundleIdentifiers: Set<String> = [],
             disabledExecutableNames: Set<String> = [], extendedBundleIdentifiers: Set<String> = []) {
            self.originalPlist = originalPlist
            self.disabledBundleIdentifiers = disabledBundleIdentifiers
            self.disabledExecutableNames = disabledExecutableNames
            self.extendedBundleIdentifiers = extendedBundleIdentifiers
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            originalPlist = try container.decode(Data.self, forKey: .originalPlist)
            disabledBundleIdentifiers = try container.decodeIfPresent(Set<String>.self, forKey: .disabledBundleIdentifiers) ?? []
            disabledExecutableNames = try container.decodeIfPresent(Set<String>.self, forKey: .disabledExecutableNames) ?? []
            extendedBundleIdentifiers = try container.decodeIfPresent(Set<String>.self, forKey: .extendedBundleIdentifiers) ?? []
        }
    }

    private let paths: InjectionPathProvider
    private let fileManager: FileManager
    private let stateDirectory: URL
    private let injectionDirectoryURL: URL?

    public init(paths: InjectionPathProvider = .init(),
                fileManager: FileManager = .default, stateDirectory: URL? = nil,
                injectionDirectoryURL: URL? = nil) {
        self.paths = paths
        self.fileManager = fileManager
        self.injectionDirectoryURL = injectionDirectoryURL
        if let stateDirectory {
            self.stateDirectory = stateDirectory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.stateDirectory = base.appendingPathComponent("FilterKit/PluginFilterBackups", isDirectory: true)
        }
    }

    /// Resolves both association sources against the current app Bundle ID and current
    /// injection-directory files. No cached application/plugin list is consulted.
    public func plugins(for application: ApplicationDescriptor) throws -> [ApplicationPluginDescriptor] {
        // Both Plugins and Applications now consume the same discovery result.
        // This prevents the two pages from applying different dylib/plist pairing rules.
        let inventory = try PluginInventoryService(paths: paths,
            fileManager: fileManager, injectionDirectoryURL: injectionDirectoryURL).scan()

        var result: [ApplicationPluginDescriptor] = []
        for item in inventory {
            let identifier = item.identifier
            let plistURL = item.plistURL
            let dylibURL = item.dylibURL
            guard let currentData = try? Data(contentsOf: plistURL) else { continue }

            let record = loadOverride(identifier: identifier)
            let baselineData = record?.originalPlist ?? currentData
            guard let baselineBundles = bundles(from: baselineData) else { continue }
            let executableNames = executables(from: baselineData) ?? []
            let appExecutable = executableName(for: application)
            let isExclusive = baselineBundles.contains(application.bundleIdentifier)
                || (appExecutable.map { executableNames.contains($0) } ?? false)
            let isExtended = record?.extendedBundleIdentifiers.contains(application.bundleIdentifier) ?? false
            guard isExclusive || isExtended else { continue }

            let currentBundles = Set(bundles(from: currentData) ?? [])
            let currentExecutables = Set(executables(from: currentData) ?? [])
            // Association editability is based on the target application class,
            // not on installation history or metadata completeness.
            let managed = application.kind == .user
            let kind: PluginAssociationKind
            switch (isExclusive, isExtended) {
            case (true, true): kind = .exclusiveAndExtended
            case (true, false): kind = .exclusive
            default: kind = .extended
            }
            result.append(ApplicationPluginDescriptor(identifier: identifier,
                                                       dylibURL: dylibURL,
                                                       plistURL: plistURL,
                                                       isEnabledForApplication: currentBundles.contains(application.bundleIdentifier)
                                                        || (appExecutable.map { currentExecutables.contains($0) } ?? false),
                                                       isFilterKitManaged: managed,
                                                       associationKind: kind,
                                                       displayName: item.displayName,
                                                       version: item.version,
                                                       author: item.author,
                                                       ownership: item.ownership,
                                                       dpkgPackage: item.dpkgPackage))
        }
        return result
    }

    /// Bundle IDs managed as extension associations for a plugin. This is intended
    /// for the Plugins detail page; Applications never edits association membership.
    public func associationSnapshot(for plugin: PluginFileReference) throws -> PluginAssociationSnapshot {
        // A plist-only artifact can still expose its declared association rules
        // in read-only diagnostics; mutation paths continue requiring both files.
        guard fileManager.fileExists(atPath: plugin.plistURL.path) else {
            throw ApplicationPluginControlError.pluginFilesMissing
        }
        let currentData = try Data(contentsOf: plugin.plistURL)
        let record = loadOverride(identifier: plugin.identifier)
        let baselineData = record?.originalPlist ?? currentData
        guard let exclusive = bundles(from: baselineData),
              let executables = executables(from: baselineData) else {
            throw ApplicationPluginControlError.unsupportedFilter
        }
        return PluginAssociationSnapshot(
            exclusiveBundleIdentifiers: exclusive,
            extendedBundleIdentifiers: (record?.extendedBundleIdentifiers ?? []).sorted(),
            exclusiveExecutableNames: executables
        )
    }

    public func extendedBundleIdentifiers(for plugin: PluginFileReference) -> Set<String> {
        Set(loadOverride(identifier: plugin.identifier)?.extendedBundleIdentifiers ?? [])
    }

    /// Adds/removes an extension association. The original plist filter is retained;
    /// the effective Bundle list is regenerated as (original + extensions) - disabled.
    public func setExtendedAssociation(_ associated: Bool, plugin: PluginFileReference,
                                       for application: ApplicationDescriptor) throws {
        guard application.kind == .user else { throw ApplicationPluginControlError.notFilterKitManaged }
        try mutate(plugin: plugin) { record, baselineBundles in
            if associated {
                record.extendedBundleIdentifiers.insert(application.bundleIdentifier)
            } else {
                record.extendedBundleIdentifiers.remove(application.bundleIdentifier)
                if !baselineBundles.contains(application.bundleIdentifier) {
                    record.disabledBundleIdentifiers.remove(application.bundleIdentifier)
                }
            }
        }
    }

    /// Application-level enablement is separate from plugin-wide enablement.
    /// It changes only this Bundle ID in the effective Filter.Bundles list.
    public func setEnabled(_ enabled: Bool, plugin: ApplicationPluginDescriptor,
                           for application: ApplicationDescriptor) throws {
        try mutate(plugin: plugin.fileReference) { record, baselineBundles in
            if baselineBundles.contains(application.bundleIdentifier)
                || record.extendedBundleIdentifiers.contains(application.bundleIdentifier) {
                if enabled { record.disabledBundleIdentifiers.remove(application.bundleIdentifier) }
                else { record.disabledBundleIdentifiers.insert(application.bundleIdentifier) }
                return
            }
            if let executable = executableName(for: application),
               (executables(from: record.originalPlist) ?? []).contains(executable) {
                if enabled { record.disabledExecutableNames.remove(executable) }
                else { record.disabledExecutableNames.insert(executable) }
                return
            }
            throw ApplicationPluginControlError.unsupportedFilter
        }
    }

    private func mutate(plugin: PluginFileReference,
                        update: (inout OverrideRecord, [String]) throws -> Void) throws {
        // File ownership controls installation, upgrade and removal, not association
        // policy. DPKG-owned plists may be updated through the same reversible
        // OverrideRecord path; the original bytes remain the authoritative baseline.
        guard fileManager.fileExists(atPath: plugin.dylibURL.path),
              fileManager.fileExists(atPath: plugin.plistURL.path) else {
            throw ApplicationPluginControlError.pluginFilesMissing
        }

        let currentData = try Data(contentsOf: plugin.plistURL)
        var record = loadOverride(identifier: plugin.identifier)
            ?? OverrideRecord(originalPlist: currentData)
        // DPKG upgrades may replace a package-owned plist while the extension
        // override record survives. Detect that replacement and rebase our saved
        // extension policy on the new package-provided original configuration.
        if let expectedCurrent = try? effectivePlist(from: record.originalPlist, record: record),
           currentData != expectedCurrent {
            record.originalPlist = currentData
            record.disabledBundleIdentifiers = []
            record.disabledExecutableNames = []
        }
        guard let baselineBundles = bundles(from: record.originalPlist) else {
            throw ApplicationPluginControlError.unsupportedFilter
        }
        try update(&record, baselineBundles)

        do {
            let output = try effectivePlist(from: record.originalPlist, record: record)
            try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            let recordURL = overrideURL(plugin.identifier)
            let previousRecordData = try? Data(contentsOf: recordURL)
            // Persist policy first, then publish the effective plist using persona
            // 99. If deployment fails, restore the previous policy record.
            try saveOverride(record, identifier: plugin.identifier)
            do {
                let directoryPath = try injectionDirectoryURL?.standardizedFileURL.path ?? paths.resolve().path
                try FileDeployer().replacePlist(data: output, at: plugin.plistURL, inDirectory: directoryPath)
            } catch {
                if let previousRecordData {
                    try? previousRecordData.write(to: recordURL, options: .atomic)
                } else {
                    try? fileManager.removeItem(at: recordURL)
                }
                // If the privileged publish reached the destination before a later
                // verification failed, restore the exact pre-edit plist as well.
                do {
                    let directoryPath = try injectionDirectoryURL?.standardizedFileURL.path ?? paths.resolve().path
                    try FileDeployer().replacePlist(data: currentData, at: plugin.plistURL, inDirectory: directoryPath)
                } catch {
                    throw ApplicationPluginControlError.writeFailed("关联写入失败：\(error.localizedDescription)；原配置恢复也失败，请重新打开插件详情检查")
                }
                throw error
            }
            NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: plugin.identifier)
        } catch {
            throw ApplicationPluginControlError.writeFailed(error.localizedDescription)
        }
    }

    private func overrideURL(_ identifier: String) -> URL {
        stateDirectory.appendingPathComponent(identifier + ".json")
    }

    private func loadOverride(identifier: String) -> OverrideRecord? {
        guard let data = try? Data(contentsOf: overrideURL(identifier)) else { return nil }
        return try? JSONDecoder().decode(OverrideRecord.self, from: data)
    }

    private func saveOverride(_ record: OverrideRecord, identifier: String) throws {
        let data = try JSONEncoder().encode(record)
        try data.write(to: overrideURL(identifier), options: .atomic)
    }

    private func executables(from data: Data) -> [String]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any] else { return nil }
        return filter["Executables"] as? [String] ?? []
    }

    private func executableName(for application: ApplicationDescriptor) -> String? {
        let infoURL = application.bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        return root["CFBundleExecutable"] as? String
    }

    private func bundles(from data: Data) -> [String]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any] else { return nil }
        // A valid Filter may use Executables/Classes rather than Bundles. Treat its
        // original Bundle association set as empty so extension associations remain
        // manageable without inventing an exclusive association.
        return filter["Bundles"] as? [String] ?? []
    }

    private func effectivePlist(from originalData: Data, record: OverrideRecord) throws -> Data {
        guard var root = try PropertyListSerialization.propertyList(from: originalData, options: [], format: nil) as? [String: Any],
              var filter = root["Filter"] as? [String: Any] else {
            throw ApplicationPluginControlError.invalidFilter
        }
        let originalBundles = filter["Bundles"] as? [String] ?? []
        var ordered = originalBundles
        for bundleID in record.extendedBundleIdentifiers.sorted() where !ordered.contains(bundleID) {
            ordered.append(bundleID)
        }
        filter["Bundles"] = ordered.filter { !record.disabledBundleIdentifiers.contains($0) }
        let originalExecutables = filter["Executables"] as? [String] ?? []
        filter["Executables"] = originalExecutables.filter { !record.disabledExecutableNames.contains($0) }
        root["Filter"] = filter
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
}
