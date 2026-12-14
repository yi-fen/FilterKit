import Foundation

public struct InjectionDirectoryPluginScanner: Sendable {
    public init() {}

    public func scan(directories: [URL], packages: [DiscoveredPluginPackage],
                     fileManager: FileManager = .default)
        -> (plugins: [DiscoveredStandalonePlugin], packageSupplementalComponents: [String: [PluginComponent]],
            scannedDirectories: [String], warnings: [String], complete: Bool) {
        var packageSupplementals: [String: [PluginComponent]] = [:]
        var warnings: [String] = []
        var scannedDirectories: [String] = []
        var seenDirectories = Set<String>()
        var found: [String: DiscoveredStandalonePlugin] = [:]
        let ownershipByPath = Dictionary(packages.flatMap { package in
            package.components.filter { $0.kind == .dynamicLibrary }.map { (canonical($0.path), package.packageIdentifier) }
        }, uniquingKeysWith: { first, _ in first })

        for directory in directories {
            let normalized = directory.resolvingSymlinksInPath().standardizedFileURL
            guard seenDirectories.insert(normalized.path).inserted else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            do {
                let entries = try fileManager.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                scannedDirectories.append(normalized.path)
                let dylibs = entries.filter { $0.pathExtension.lowercased() == "dylib" && fileManager.fileExists(atPath: $0.path) }
                var plistByDylibName: [String: URL] = [:]
                for entry in entries where fileManager.fileExists(atPath: entry.path) {
                    let name = entry.lastPathComponent
                    if name.lowercased().hasSuffix(".plist.filterkit-disabled") {
                        let stem = String(name.dropLast(".plist.filterkit-disabled".count))
                        plistByDylibName[stem] = URL(fileURLWithPath: entry.path.replacingOccurrences(of: ".filterkit-disabled", with: ""))
                    } else if entry.pathExtension.lowercased() == "plist" {
                        plistByDylibName[entry.deletingPathExtension().lastPathComponent] = entry
                    }
                }
                let plists = plistByDylibName
                for dylib in dylibs {
                    let physical = canonical(dylib.path)
                    let plist = plists[dylib.deletingPathExtension().lastPathComponent]
                    if let ownerPackageID = ownershipByPath[physical] {
                        // Some packages create their filter plist from maintainer scripts,
                        // so the plist may be absent from dpkg's .list manifest. Pair it
                        // with the package-owned dylib but do not claim dpkg ownership for it.
                        if let plist {
                            packageSupplementals[ownerPackageID, default: []].append(
                                PluginComponent(path: canonical(plist.path), kind: .filterPlist, presence: .present))
                        }
                        continue // the whole DEB remains one plugin row
                    }
                    let metadata = plist.flatMap { candidate in
                        let disabled = URL(fileURLWithPath: candidate.path + ".filterkit-disabled")
                        return readMetadata(at: fileManager.fileExists(atPath: candidate.path) ? candidate : disabled)
                    }
                    // Absence from dpkg .list cannot prove non-ownership: maintainer scripts
                    // may create files that are intentionally absent from the file manifest.
                    let item = DiscoveredStandalonePlugin(displayName: metadata?.name ?? dylib.deletingPathExtension().lastPathComponent,
                        dylibPath: physical, plistPath: plist.map { canonical($0.path) },
                        version: metadata?.version, author: metadata?.author, ownership: .unknown)
                    found[item.dylibPath] = item
                }
            } catch {
                warnings.append("无法读取注入目录 \(directory.path)：\(error.localizedDescription)")
            }
        }
        if scannedDirectories.isEmpty { warnings.append("未找到可读取的 ElleKit TweakInject / MobileSubstrate 兼容注入目录。") }
        return (found.values.sorted { $0.dylibPath < $1.dylibPath }, packageSupplementals,
                scannedDirectories, warnings, !scannedDirectories.isEmpty && warnings.isEmpty)
    }

    private func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func readMetadata(at url: URL) -> (name: String?, version: String?, author: String?)? {
        guard let data = try? Data(contentsOf: url),
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        func value(_ keys: [String]) -> String? {
            for key in keys {
                if let text = root[key] as? String {
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { return clean }
                }
            }
            return nil
        }
        return (value(["Name", "CFBundleName"]), value(["Version", "CFBundleVersion"]), value(["Author", "Creator"]))
    }
}
