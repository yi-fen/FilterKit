import Foundation

public enum FilterPlistRuntimeError: Error, Equatable, LocalizedError {
    case noFilterPlists
    case missingFilter(String)
    case unsupportedFilterShape(String)
    case noMatchingBundle(String)
    case fileOperation(String)

    public var errorDescription: String? {
        switch self {
        case .noFilterPlists: return "该插件没有可控制的 Filter Plist，无法保证停用。"
        case .missingFilter(let path): return "找不到 Filter Plist：\(path)"
        case .unsupportedFilterShape(let path): return "Filter Plist 含有 Bundles 以外的匹配条件，当前版本无法安全地按 APP 控制：\(path)"
        case .noMatchingBundle(let id): return "没有在插件原始 Filter Plist 中找到目标 APP：\(id)"
        case .fileOperation(let message): return message
        }
    }
}

/// Applies the two existing switches to substrate/ElleKit filter plists.
/// It never kills processes: changed filters take effect when the target APP is launched again.
public struct FilterPlistRuntimeController: Sendable {
    private let fm: SendableFileManager
    private let fileMutations: JailbreakFileMutationExecutor
    public var fileManager: FileManager { fm.fileManager }
    private let disabledSuffix = ".filterkit-disabled"
    private let originalSuffix = ".filterkit-original"
    private let metadataSuffix = ".filterkit-original-meta"

    private struct BackupMetadata: Codable {
        let packageIdentifier: String?
        let packageVersion: String?
    }

    public init(fileManager: FileManager = .default) {
        self.fm = SendableFileManager(fileManager)
        self.fileMutations = JailbreakFileMutationExecutor(fileManager: fileManager)
    }

    public func setPluginEnabled(_ enabled: Bool, plugin: Plugin) throws {
        let paths = uniquePaths(plugin.originalFilterFiles)
        guard !paths.isEmpty else { throw FilterPlistRuntimeError.noFilterPlists }
        try validateComponentCoverage(plugin: plugin, plistPaths: paths)
        var moves: [(URL, URL)] = []
        for path in paths {
            let active = URL(fileURLWithPath: path)
            let disabled = URL(fileURLWithPath: path + disabledSuffix)
            let hasActive = fileManager.fileExists(atPath: active.path)
            let hasDisabled = fileManager.fileExists(atPath: disabled.path)
            if hasActive && hasDisabled {
                throw FilterPlistRuntimeError.fileOperation("同时发现启用与停用状态的 Plist（可能发生过外部 DPKG 升级），为避免覆盖新文件，已拒绝切换：\(path)")
            }
            if enabled {
                if hasDisabled { moves.append((disabled, active)) }
                else if !hasActive { throw FilterPlistRuntimeError.missingFilter(path) }
            } else {
                if hasActive { moves.append((active, disabled)) }
                else if !hasDisabled { throw FilterPlistRuntimeError.missingFilter(path) }
            }
        }
        var completed: [(URL, URL)] = []
        do {
            for (source, destination) in moves {
                try fileMutations.moveItem(at: source, to: destination, allowPrivilegedFallback: isInjectionDirectory(source.deletingLastPathComponent()))
                completed.append((source, destination))
            }
        } catch {
            for (source, destination) in completed.reversed() {
                if fileManager.fileExists(atPath: destination.path) {
                    try? fileMutations.moveItem(at: destination, to: source, allowPrivilegedFallback: isInjectionDirectory(source.deletingLastPathComponent()))
                }
            }
            throw FilterPlistRuntimeError.fileOperation(error.localizedDescription)
        }
    }

    public func synchronizeRelations(plugin: Plugin, controls: [PluginApplicationControl]) throws {
        let paths = uniquePaths(plugin.originalFilterFiles)
        guard !paths.isEmpty else { throw FilterPlistRuntimeError.noFilterPlists }
        try validateComponentCoverage(plugin: plugin, plistPaths: paths)
        let controlMap = Dictionary(controls.filter { $0.pluginID == plugin.id }.map {
            ($0.bundleIdentifier.lowercased(), $0.isEnabled)
        }, uniquingKeysWith: { _, latest in latest })
        var plannedWrites: [(target: URL, data: Data, baseline: Data, reference: URL)] = []
        var newBackups: [(destination: URL, metadata: URL, baseline: Data, reference: URL)] = []
        for path in paths {
            let activeURL = URL(fileURLWithPath: path)
            let disabledURL = URL(fileURLWithPath: path + disabledSuffix)
            let hasActive = fileManager.fileExists(atPath: activeURL.path)
            let hasDisabled = fileManager.fileExists(atPath: disabledURL.path)
            if hasActive && hasDisabled {
                throw FilterPlistRuntimeError.fileOperation("同时发现启用与停用状态的 Plist（可能发生过外部 DPKG 升级），拒绝覆盖：\(path)")
            }
            let targetURL = hasDisabled ? disabledURL : activeURL
            let originalURL = URL(fileURLWithPath: path + originalSuffix)
            let metadataURL = URL(fileURLWithPath: path + metadataSuffix)
            if fileManager.fileExists(atPath: originalURL.path), fileManager.fileExists(atPath: metadataURL.path),
               let metadataData = try? Data(contentsOf: metadataURL),
               let metadata = try? JSONDecoder().decode(BackupMetadata.self, from: metadataData),
               let previousVersion = metadata.packageVersion, let currentVersion = plugin.packageVersion,
               previousVersion != currentVersion {
                throw FilterPlistRuntimeError.fileOperation("检测到 DPKG 包版本已从 \(previousVersion) 更新为 \(currentVersion)，原始 Plist 备份需要迁移；为避免覆盖新版本配置，已拒绝修改。")
            }
            let sourceURL = fileManager.fileExists(atPath: originalURL.path) ? originalURL : targetURL
            guard fileManager.fileExists(atPath: sourceURL.path) else { throw FilterPlistRuntimeError.missingFilter(path) }
            let baseline = try Data(contentsOf: sourceURL)
            guard var root = try PropertyListSerialization.propertyList(from: baseline, options: [], format: nil) as? [String: Any],
                  var filter = root["Filter"] as? [String: Any],
                  let bundles = filter["Bundles"] as? [String] else {
                throw FilterPlistRuntimeError.unsupportedFilterShape(path)
            }
            guard Set(filter.keys).isSubset(of: ["Bundles"]) else {
                throw FilterPlistRuntimeError.unsupportedFilterShape(path)
            }
            let allRelations = Set(bundles + Array(plugin.extendedBundleIdentifiers))
            let effective = allRelations.filter { controlMap[$0.lowercased()] ?? true }.sorted()
            filter["Bundles"] = effective
            root["Filter"] = filter
            let output = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
            plannedWrites.append((targetURL, output, baseline, sourceURL))
            if !fileManager.fileExists(atPath: originalURL.path) && sourceURL == targetURL {
                // Preserve the exact vendor-supplied bytes for relation projection and restoration.
                newBackups.append((originalURL, metadataURL, baseline, targetURL))
            }
        }
        do {
            for backup in newBackups {
                try fileMutations.write(backup.baseline, to: backup.destination, preserving: backup.reference, allowPrivilegedFallback: isInjectionDirectory(backup.destination.deletingLastPathComponent()))
                let metadata = BackupMetadata(packageIdentifier: plugin.packageIdentifier, packageVersion: plugin.packageVersion)
                try fileMutations.write(try JSONEncoder().encode(metadata), to: backup.metadata, preserving: backup.reference, allowPrivilegedFallback: isInjectionDirectory(backup.metadata.deletingLastPathComponent()))
            }
            for write in plannedWrites {
                try fileMutations.write(write.data, to: write.target, preserving: write.reference, allowPrivilegedFallback: isInjectionDirectory(write.target.deletingLastPathComponent()))
            }
        } catch {
            for write in plannedWrites {
                try? fileMutations.write(write.baseline, to: write.target, preserving: write.reference, allowPrivilegedFallback: isInjectionDirectory(write.target.deletingLastPathComponent()))
            }
            for backup in newBackups {
                if fileManager.fileExists(atPath: backup.destination.path) { try? fileMutations.removeItem(at: backup.destination, allowPrivilegedFallback: isInjectionDirectory(backup.destination.deletingLastPathComponent())) }
                if fileManager.fileExists(atPath: backup.metadata.path) { try? fileMutations.removeItem(at: backup.metadata, allowPrivilegedFallback: isInjectionDirectory(backup.metadata.deletingLastPathComponent())) }
            }
            throw FilterPlistRuntimeError.fileOperation(error.localizedDescription)
        }
    }

    public func restoreOriginalPlists(plugin: Plugin) throws {
        for path in uniquePaths(plugin.originalFilterFiles) {
            let original = URL(fileURLWithPath: path + originalSuffix)
            guard fileManager.fileExists(atPath: original.path) else { continue }
            let active = URL(fileURLWithPath: path)
            let disabled = URL(fileURLWithPath: path + disabledSuffix)
            let destination = fileManager.fileExists(atPath: disabled.path) ? disabled : active
            try fileMutations.write(try Data(contentsOf: original), to: destination, preserving: destination, allowPrivilegedFallback: isInjectionDirectory(destination.deletingLastPathComponent()))
            try fileMutations.removeItem(at: original, allowPrivilegedFallback: isInjectionDirectory(original.deletingLastPathComponent()))
            let metadata = URL(fileURLWithPath: path + metadataSuffix)
            if fileManager.fileExists(atPath: metadata.path) { try fileMutations.removeItem(at: metadata, allowPrivilegedFallback: isInjectionDirectory(metadata.deletingLastPathComponent())) }
        }
    }

    private func validateComponentCoverage(plugin: Plugin, plistPaths: [String]) throws {
        let dylibs = plugin.components.filter(\.isInjectionLibrary)
        guard !dylibs.isEmpty else { return }
        let plistStems = Set(plistPaths.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased() })
        let uncovered = dylibs.filter {
            plistStems.contains(URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent.lowercased()) == false
        }
        guard uncovered.isEmpty else {
            throw FilterPlistRuntimeError.fileOperation("以下注入 dylib 没有同名 Filter Plist，无法保证整包开关完整生效：\(uncovered.map(\.fileName).joined(separator: ", "))")
        }
    }

    private func isInjectionDirectory(_ directory: URL) -> Bool {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let isKnownInjectionRoot = path.hasSuffix("/usr/lib/TweakInject")
            || path.hasSuffix("/Library/MobileSubstrate/DynamicLibraries")
        guard isKnownInjectionRoot else { return false }
        let jailbreakRoot = RuntimeJailbreakPathProviders.rootHideJBRoot()
            ?? RuntimeJailbreakPathProviders.librootJBRoot()
            ?? RuntimeJailbreakPathProviders.executableAdjacentJBRoot()
            ?? "/var/jb"
        let normalizedRoot = URL(fileURLWithPath: jailbreakRoot).resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasPrefix(normalizedRoot + "/")
    }

    private func uniquePaths(_ paths: [String]) -> [String] { Array(Set(paths)).sorted() }
}
