import Foundation

public enum OriginalFilterRelationParser {
    /// Reads only the vendor-supplied Filter.Bundles values. It never edits or rewrites source plist data.
    public static func bundleIdentifiers(from plistData: Data) throws -> Set<String> {
        let object = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        guard let root = object as? [String: Any],
              let filter = root["Filter"] as? [String: Any] else { return [] }
        let bundles = filter["Bundles"] as? [String] ?? []
        return Set(bundles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
    }

    public static func relations(for plugin: Plugin) throws -> Set<PluginApplicationRelation> {
        var result = Set(plugin.extendedBundleIdentifiers.map {
            PluginApplicationRelation(pluginID: plugin.id, bundleIdentifier: $0, origin: .extended)
        })
        if let original = plugin.originalFilter {
            for bundleID in try bundleIdentifiers(from: original) {
                result.insert(PluginApplicationRelation(pluginID: plugin.id,
                    bundleIdentifier: bundleID, origin: .originalPlist))
            }
        }
        for path in plugin.originalFilterFiles {
            let live = URL(fileURLWithPath: path)
            let backup = URL(fileURLWithPath: path + ".filterkit-original")
            let disabled = URL(fileURLWithPath: path + ".filterkit-disabled")
            let source = FileManager.default.fileExists(atPath: backup.path) ? backup
                : (FileManager.default.fileExists(atPath: live.path) ? live : disabled)
            let data = try Data(contentsOf: source)
            for bundleID in try bundleIdentifiers(from: data) {
                result.insert(PluginApplicationRelation(pluginID: plugin.id,
                    bundleIdentifier: bundleID, origin: .originalPlist))
            }
        }
        return result
    }

    /// Returns independently readable relation sources. A malformed vendor plist must not
    /// erase valid user-owned extended relations; callers can separately surface the plist error.
    public static func relationsBestEffort(for plugin: Plugin) -> Set<PluginApplicationRelation> {
        var result = Set(plugin.extendedBundleIdentifiers.map {
            PluginApplicationRelation(pluginID: plugin.id, bundleIdentifier: $0, origin: .extended)
        })
        if let original = plugin.originalFilter,
           let bundleIDs = try? bundleIdentifiers(from: original) {
            for bundleID in bundleIDs {
                result.insert(PluginApplicationRelation(pluginID: plugin.id,
                    bundleIdentifier: bundleID, origin: .originalPlist))
            }
        }
        for path in plugin.originalFilterFiles {
            let live = URL(fileURLWithPath: path)
            let backup = URL(fileURLWithPath: path + ".filterkit-original")
            let disabled = URL(fileURLWithPath: path + ".filterkit-disabled")
            let source = FileManager.default.fileExists(atPath: backup.path) ? backup
                : (FileManager.default.fileExists(atPath: live.path) ? live : disabled)
            guard let data = try? Data(contentsOf: source),
                  let bundleIDs = try? bundleIdentifiers(from: data) else { continue }
            for bundleID in bundleIDs {
                result.insert(PluginApplicationRelation(pluginID: plugin.id,
                    bundleIdentifier: bundleID, origin: .originalPlist))
            }
        }
        return result
    }
}
