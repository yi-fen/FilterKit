import Foundation

/// Creates the same FilterKit-managed ElleKit plist shape for extracted DEB
/// components that do not ship a companion plist. A missing target bundle ID
/// does not suppress plist creation; an empty Bundles array is recorded explicitly.
public enum NativeFallbackPlistFactory {
    public static func make(bundleIdentifier: String?, dylibName: String) throws -> Data {
        let stem = URL(fileURLWithPath: dylibName).deletingPathExtension().lastPathComponent
        let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let suffixSource = bundleID.isEmpty ? stem.lowercased() : "\(bundleID).\(stem)".lowercased()
        let suffix = String(suffixSource.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-"
                ? Character(scalar) : "-"
        }).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        var metadata: [String: Any] = [
            "Managed": true, "SchemaVersion": 1, "Identifier": "com.filterkit.native.\(suffix)",
            "InstallationType": "NativeFallback", "OriginalPlist": false,
            "SourceDylib": dylibName
        ]
        if !bundleID.isEmpty { metadata["TargetBundleIdentifier"] = bundleID }
        let root: [String: Any] = [
            "Name": stem, "Identifier": "com.filterkit.native.\(suffix)",
            "Filter": ["Bundles": bundleID.isEmpty ? [] : [bundleID]],
            "FilterKit": metadata
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
}
