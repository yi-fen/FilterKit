import Foundation

/// Reads the active injection directory on every request. It deliberately does not
/// persist a plugin inventory snapshot; the filesystem remains the source of truth.
public struct PluginInventoryService {
    private let paths: InjectionPathProvider
    private let registry: ManagedPluginRegistry
    private let fileManager: FileManager
    private let injectionDirectoryURL: URL?

    public init(paths: InjectionPathProvider = .init(), registry: ManagedPluginRegistry = .init(),
                fileManager: FileManager = .default, injectionDirectoryURL: URL? = nil) {
        self.paths = paths
        self.registry = registry
        self.fileManager = fileManager
        self.injectionDirectoryURL = injectionDirectoryURL
    }

    /// Scans file artifacts first, resolves package ownership independently, then
    /// folds all components owned by the same Debian package into one entity.
    public func scanGroups() throws -> [PluginInventoryGroup] {
        PluginInventoryGroup.grouped(try scan())
    }

    public func scan() throws -> [PluginInventoryItem] {
        let directory: URL
        let logicalInjectionDirectory: String
        if let injectionDirectoryURL {
            directory = injectionDirectoryURL
            logicalInjectionDirectory = "/usr/lib/TweakInject"
        } else {
            do {
                let resolved = try paths.resolve()
                directory = URL(fileURLWithPath: resolved.path, isDirectory: true)
                logicalInjectionDirectory = resolved.logicalPath
            } catch {
                throw PluginInventoryError.injectionDirectoryUnavailable
            }
        }

        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [])
        } catch {
            throw PluginInventoryError.directoryUnreadable(error.localizedDescription)
        }

        // ElleKit's Rootless loader enumerates both .dylib and .plist artifacts,
        // strips only the final extension, deduplicates the basenames, then loads
        // the matching pair. Mirror that discovery boundary without recursive scans.
        let regularFiles = urls.filter { url in
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        var artifacts: [String: (dylib: URL?, plist: URL?)] = [:]
        for url in regularFiles {
            let ext = url.pathExtension
            // ElleKit's upstream loader matches lowercase suffixes exactly.
            guard ext == "dylib" || ext == "plist" else { continue }
            let identifier = url.deletingPathExtension().lastPathComponent
            var pair = artifacts[identifier] ?? (nil, nil)
            if ext == "dylib" { pair.dylib = url } else { pair.plist = url }
            artifacts[identifier] = pair
        }

        let allArtifactPaths = artifacts.values.flatMap { pair in [pair.dylib?.path, pair.plist?.path].compactMap { $0 } }
        let dpkgOwners = DPKGPackageOwnershipResolver(databaseIndex: .init(
            logicalTweakDirectory: logicalInjectionDirectory)).packagesOwning(paths: allArtifactPaths)

        var result: [PluginInventoryItem] = []
        result.reserveCapacity(artifacts.count)
        for (identifier, pair) in artifacts {
            // Keep expected URLs stable for UI and diagnostics when one half is absent.
            let dylib = pair.dylib ?? directory.appendingPathComponent(identifier).appendingPathExtension("dylib")
            let plist = pair.plist ?? directory.appendingPathComponent(identifier).appendingPathExtension("plist")
            let plistData = pair.plist.flatMap { try? Data(contentsOf: $0) }
            let parsed = plistData.flatMap(parseMetadata)
            let informationStatus: PluginInformationStatus
            if pair.dylib == nil {
                informationStatus = .missingDylib
            } else if pair.plist == nil {
                informationStatus = .autoCompletable
            } else if parsed != nil {
                informationStatus = .complete
            } else {
                informationStatus = .invalid
            }

            let metadataURL = pair.dylib ?? pair.plist!
            let values = try? metadataURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let isManaged = pair.dylib != nil && registry.containsNativeInstallation(
                identifier: identifier, dylibPath: dylib.path, plistPath: plist.path)
            // The live DPKG database is authoritative. dpkg-query is only the
            // resolver's fallback when the .list path representation differs.
            let dylibOwner = pair.dylib.flatMap { dpkgOwners[$0.path] }
            let plistOwner = pair.plist.flatMap { dpkgOwners[$0.path] }
            // Conflicting ownership between the two halves is ambiguous; never
            // guess which package controls this logical plugin.
            let dpkgPackage: DPKGPackageMetadata?
            if let dylibOwner, let plistOwner, dylibOwner.identifier != plistOwner.identifier {
                dpkgPackage = nil
            } else {
                dpkgPackage = dylibOwner ?? plistOwner
            }
            // Real, consistent DPKG ownership always wins over a stale Native receipt.
            let ownership: PluginOwnership = dpkgPackage != nil ? .dpkg : (isManaged && dylibOwner == nil && plistOwner == nil ? .filterKit : .externalOrUnknown)
            result.append(PluginInventoryItem(
                identifier: identifier,
                displayName: parsed?.name ?? identifier,
                dylibURL: dylib,
                plistURL: plist,
                fileSize: size,
                modifiedAt: values?.contentModificationDate,
                version: parsed?.version,
                author: parsed?.author,
                isFilterKitManaged: ownership == .filterKit,
                informationStatus: informationStatus,
                ownership: ownership,
                dpkgPackage: dpkgPackage
            ))
        }

        return result.sorted {
            let order = $0.displayName.localizedStandardCompare($1.displayName)
            return order == .orderedSame ? $0.identifier < $1.identifier : order == .orderedAscending
        }
    }

    private func parseMetadata(_ data: Data) -> (name: String?, version: String?, author: String?)? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any] else { return nil }
        // ElleKit decodes these optional fields as [String]?. A wrong value type
        // makes the upstream Codable decode fail, so do not mark such a plist complete.
        if let bundles = filter["Bundles"], !(bundles is [String]) { return nil }
        if let executables = filter["Executables"], !(executables is [String]) { return nil }
        // Common optional metadata keys are read when present. Filename remains the
        // stable fallback; metadata absence never causes a valid Filter plist to vanish.
        let name = (root["Name"] as? String) ?? (root["CFBundleName"] as? String)
        let version = (root["Version"] as? String) ?? (root["CFBundleVersion"] as? String)
        let author = (root["Author"] as? String)
        _ = filter
        return (name, version, author)
    }
}
