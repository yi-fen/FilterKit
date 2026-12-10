import Foundation

/// Mirrors Choicy's discovery boundary: enumerate the active injection directory,
/// start from each plist, and pair only a same-basename dylib. DPKG ownership is a
/// separate pass over status + info/*.list and uses the dylib as the authoritative file.
public struct PluginInventoryService {
    private let paths: InjectionPathProvider
    private let fileManager: FileManager
    private let injectionDirectoryURL: URL?
    private let dpkgIndex: DPKGPackageDatabaseIndex

    public init(paths: InjectionPathProvider = .init(), fileManager: FileManager = .default,
                injectionDirectoryURL: URL? = nil, dpkgIndex: DPKGPackageDatabaseIndex = .init()) {
        self.paths = paths
        self.fileManager = fileManager
        self.injectionDirectoryURL = injectionDirectoryURL
        self.dpkgIndex = dpkgIndex
    }

    public func scan() throws -> [PluginInventoryItem] {
        let directory: URL
        let injectionDirectory: InjectionDirectory
        if let injectionDirectoryURL {
            directory = injectionDirectoryURL.standardizedFileURL
            injectionDirectory = InjectionDirectory(path: directory.path,
                logicalPath: "/usr/lib/TweakInject", canonicalPath: directory.resolvingSymlinksInPath().path,
                environment: .unknown)
        } else {
            do {
                injectionDirectory = try paths.resolve()
                directory = URL(fileURLWithPath: injectionDirectory.path, isDirectory: true)
            } catch { throw PluginInventoryError.injectionDirectoryUnavailable }
        }

        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        } catch { throw PluginInventoryError.directoryUnreadable(error.localizedDescription) }

        let regularFiles = urls.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        let dylibs = Dictionary(regularFiles.filter { $0.pathExtension == "dylib" }
            .map { ($0.deletingPathExtension().lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })

        let pairs: [(identifier: String, dylib: URL, plist: URL)] = regularFiles.compactMap { plist in
            guard plist.pathExtension == "plist" else { return nil }
            let identifier = plist.deletingPathExtension().lastPathComponent
            guard let dylib = dylibs[identifier] else { return nil }
            return (identifier, dylib, plist)
        }
        let ownerships = dpkgIndex.ownerships(of: pairs.map(\.dylib), directory: injectionDirectory)

        var result: [PluginInventoryItem] = []
        result.reserveCapacity(pairs.count)
        for pair in pairs {
            let metadata = parseMetadata((try? Data(contentsOf: pair.plist)) ?? Data())
            let package: DPKGPackageMetadata?
            if let ownership = ownerships[pair.dylib.standardizedFileURL.path],
               case .owned(let resolved) = ownership {
                package = resolved
            } else {
                package = nil
            }
            let owner: PluginOwnership = package == nil ? .filterKit : .dpkg
            result.append(PluginInventoryItem(
                identifier: metadata.identifier ?? pair.identifier,
                displayName: metadata.name ?? package?.name ?? pair.identifier,
                dylibURL: pair.dylib,
                plistURL: pair.plist,
                version: metadata.version ?? package?.version,
                author: metadata.author ?? package?.author,
                ownership: owner,
                dpkgPackage: package
            ))
        }

        return result.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.identifier < $1.identifier : order == .orderedAscending
        }
    }

    private func parseMetadata(_ data: Data) -> (identifier: String?, name: String?, version: String?, author: String?) {
        guard !data.isEmpty,
              let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return (nil, nil, nil, nil)
        }
        let filterKit = root["FilterKit"] as? [String: Any]
        let isFilterKitManaged = filterKit?["Managed"] as? Bool == true
        return (
            isFilterKitManaged ? nonEmpty(filterKit?["Identifier"] as? String) : nil,
            nonEmpty(root["Name"] as? String) ?? nonEmpty(root["CFBundleName"] as? String),
            nonEmpty(root["Version"] as? String) ?? nonEmpty(root["CFBundleVersion"] as? String),
            nonEmpty(root["Author"] as? String) ?? nonEmpty(root["Creator"] as? String)
        )
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
