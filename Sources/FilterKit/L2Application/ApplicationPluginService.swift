import Foundation

/// One authoritative association resolver for Applications and Plugins.
/// Original Filter.Bundles entries are read-only exclusive associations;
/// FilterKit extension associations are stored separately and merged into the
/// effective ElleKit Filter.Bundles configuration for FilterKit-managed files.
public struct ApplicationPluginService {
    private struct OverrideRecord: Codable, Sendable, Equatable {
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
    private let nativeExecutor: NativeDeploymentExecutor
    private let mutationLock: NSRecursiveLock

    public init(paths: InjectionPathProvider = .init(),
                fileManager: FileManager = .default, stateDirectory: URL? = nil,
                injectionDirectoryURL: URL? = nil,
                nativeExecutor: NativeDeploymentExecutor = .init()) {
        self.paths = paths
        self.fileManager = fileManager
        self.injectionDirectoryURL = injectionDirectoryURL
        self.nativeExecutor = nativeExecutor
        self.mutationLock = NSRecursiveLock()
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
        let bundleIdentifier = application.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidBundleIdentifier(bundleIdentifier) else {
            throw ApplicationPluginControlError.writeFailed("目标应用 Bundle ID 无效，未修改插件配置。")
        }
        try mutate(plugin: plugin) { record, baselineBundles in
            if associated {
                // An original exclusive association already includes this app; do
                // not create a redundant FilterKit extension record for it.
                if !baselineBundles.contains(bundleIdentifier) {
                    record.extendedBundleIdentifiers.insert(bundleIdentifier)
                }
            } else {
                record.extendedBundleIdentifiers.remove(bundleIdentifier)
                if !baselineBundles.contains(bundleIdentifier) {
                    record.disabledBundleIdentifiers.remove(bundleIdentifier)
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
        mutationLock.lock()
        defer { mutationLock.unlock() }

        // File ownership controls installation, upgrade and removal, not association
        // policy. DPKG-owned plists may be updated through this reversible override path.
        guard fileManager.fileExists(atPath: plugin.dylibURL.path),
              fileManager.fileExists(atPath: plugin.plistURL.path) else {
            throw ApplicationPluginControlError.pluginFilesMissing
        }

        let currentData = try Data(contentsOf: plugin.plistURL)
        guard let currentRoot = try? PropertyListSerialization.propertyList(from: currentData, options: [], format: nil) as? [String: Any],
              currentRoot["Filter"] is [String: Any] else {
            throw ApplicationPluginControlError.invalidFilter
        }

        let stateURL = overrideURL(plugin.identifier)
        let previousStateData = try? Data(contentsOf: stateURL)
        var record = loadOverride(identifier: plugin.identifier)
            ?? OverrideRecord(originalPlist: currentData)

        // If a DPKG upgrade replaced its plist, rebase the saved association policy
        // onto the package's new original bytes while preserving extension intent.
        if let expectedCurrent = try? effectivePlist(from: record.originalPlist, record: record),
           currentData != expectedCurrent {
            record.originalPlist = currentData
            record.disabledBundleIdentifiers = []
            record.disabledExecutableNames = []
        }
        guard let baselineBundles = bundles(from: record.originalPlist) else {
            throw ApplicationPluginControlError.unsupportedFilter
        }
        let oldRecord = record
        try update(&record, baselineBundles)
        guard record != oldRecord else { return } // Idempotent add/remove; no disk write.

        let output = try effectivePlist(from: record.originalPlist, record: record)
        guard let outputRoot = try? PropertyListSerialization.propertyList(from: output, options: [], format: nil) as? [String: Any],
              outputRoot["Filter"] is [String: Any] else {
            throw ApplicationPluginControlError.invalidFilter
        }

        do {
            try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            try nativeExecutor.replaceConfiguration(output, at: plugin.plistURL)
            // Verify the visible destination independently of the writer's own
            // staging checks before committing FilterKit's reversible state record.
            guard try Data(contentsOf: plugin.plistURL) == output else {
                throw PluginInstallError.fileVerificationFailed(plugin.plistURL.path)
            }
            try saveOverride(record, identifier: plugin.identifier)
            guard loadOverride(identifier: plugin.identifier) == record else {
                throw PluginInstallError.fileVerificationFailed(stateURL.path)
            }
            NotificationCenter.default.post(name: .filterKitPluginInventoryDidChange, object: plugin.identifier)
        } catch {
            let originalFailure = error.localizedDescription
            var restorationFailures: [String] = []
            do {
                try nativeExecutor.replaceConfiguration(currentData, at: plugin.plistURL)
                guard try Data(contentsOf: plugin.plistURL) == currentData else {
                    throw PluginInstallError.fileVerificationFailed(plugin.plistURL.path)
                }
            } catch { restorationFailures.append("恢复原始 Plist 失败：\(error.localizedDescription)") }

            do {
                if let previousStateData {
                    try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
                    try previousStateData.write(to: stateURL, options: .atomic)
                    guard try Data(contentsOf: stateURL) == previousStateData else {
                        throw PluginInstallError.fileVerificationFailed(stateURL.path)
                    }
                } else if fileManager.fileExists(atPath: stateURL.path) {
                    try fileManager.removeItem(at: stateURL)
                }
            } catch { restorationFailures.append("恢复 FilterKit 关联记录失败：\(error.localizedDescription)") }

            if restorationFailures.isEmpty {
                throw ApplicationPluginControlError.writeFailed("\(originalFailure)；原始 Plist 和关联记录均已恢复。")
            }
            throw ApplicationPluginControlError.writeFailed(
                "\(originalFailure)；\(restorationFailures.joined(separator: "；")) 请检查 Tweakinject 配置及 FilterKit 关联备份。")
        }
    }

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 255,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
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
        let destination = overrideURL(identifier)
        try fileManager.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        guard try Data(contentsOf: destination) == data else {
            throw PluginInstallError.fileVerificationFailed(destination.path)
        }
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
