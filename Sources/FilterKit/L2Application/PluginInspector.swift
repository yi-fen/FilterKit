import Foundation

public struct PluginInspector {
    public init() {}

    public func inspectAll(_ url: URL, targetBundleIdentifier: String? = nil) throws -> [PluginInspection] {
        guard url.pathExtension.lowercased() == "zip" else {
            return [try inspect(url, targetBundleIdentifier: targetBundleIdentifier)]
        }
        let bundleID = targetBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let staged = try ZIPPluginStager().stage(url)
        do {
            var components: [PluginInspectionComponent] = []
            for component in staged.components {
                try validateMachO(component.dylibURL)
                let filterData: Data
                if let plistURL = component.plistURL {
                    filterData = try Data(contentsOf: plistURL)
                    try validateFilterPlist(filterData)
                } else {
                    guard !bundleID.isEmpty else { throw PluginInstallError.targetBundleIdentifierMissing }
                    filterData = try generatedFilter(bundleID, dylibName: component.dylibURL.lastPathComponent)
                }
                components.append(PluginInspectionComponent(
                    pluginIdentifier: component.dylibURL.deletingPathExtension().lastPathComponent,
                    dylibURL: component.dylibURL, plistURL: component.plistURL, generatedPlist: filterData))
            }
            guard let first = components.first else { throw PluginInstallError.unsupportedInput }
            return [PluginInspection(sourceURL: url, kind: .zip, route: .nativeFiles,
                pluginIdentifier: first.pluginIdentifier, dylibURL: first.dylibURL,
                plistURL: first.plistURL, generatedPlist: first.generatedPlist,
                workspaceURL: staged.workspaceURL,
                additionalComponents: Array(components.dropFirst()))]
        } catch {
            try? FileManager.default.removeItem(at: staged.workspaceURL)
            throw error
        }
    }

    public func inspect(_ url: URL, targetBundleIdentifier: String? = nil) throws -> PluginInspection {
        let bundleID = targetBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch url.pathExtension.lowercased() {
        case "deb":
            let integrity = try DebianPackageIntegrityEngine().inspect(url)
            guard integrity.classification == .completeDeb else {
                // Do not send incomplete/unknown .deb files to DPKG. Native extraction
                // of confirmed plugin payloads is handled by the later unified router.
                throw PluginInstallError.invalidDeb
            }
            return PluginInspection(sourceURL: url, kind: .deb, route: .dpkg,
                                    pluginIdentifier: url.deletingPathExtension().lastPathComponent)
        case "dylib":
            try validateMachO(url)
            let sibling = url.deletingPathExtension().appendingPathExtension("plist")
            let plist: Data
            let plistURL: URL?
            if FileManager.default.fileExists(atPath: sibling.path) {
                plist = try Data(contentsOf: sibling)
                try validateFilterPlist(plist)
                plistURL = sibling
            } else {
                guard !bundleID.isEmpty else { throw PluginInstallError.targetBundleIdentifierMissing }
                plist = try generatedFilter(bundleID, dylibName: url.lastPathComponent)
                plistURL = nil
            }
            return PluginInspection(sourceURL: url, kind: .dylib, route: .nativeFiles,
                                    pluginIdentifier: url.deletingPathExtension().lastPathComponent,
                                    dylibURL: url, plistURL: plistURL, generatedPlist: plist)
        case "plist":
            let dylib = url.deletingPathExtension().appendingPathExtension("dylib")
            guard FileManager.default.fileExists(atPath: dylib.path) else { throw PluginInstallError.missingDylibPair }
            try validateMachO(dylib)
            let plist = try Data(contentsOf: url)
            try validateFilterPlist(plist)
            return PluginInspection(sourceURL: url, kind: .plist, route: .nativeFiles,
                                    pluginIdentifier: dylib.deletingPathExtension().lastPathComponent,
                                    dylibURL: dylib, plistURL: url, generatedPlist: plist)
        case "zip":
            let staged = try ZIPPluginStager().stage(url)
            do {
                try validateMachO(staged.dylibURL)
                let filterData: Data
                if let plistURL = staged.plistURL {
                    filterData = try Data(contentsOf: plistURL)
                    try validateFilterPlist(filterData)
                } else {
                    guard !bundleID.isEmpty else { throw PluginInstallError.targetBundleIdentifierMissing }
                    filterData = try generatedFilter(bundleID, dylibName: staged.dylibURL.lastPathComponent)
                }
                return PluginInspection(sourceURL: url, kind: .zip, route: .nativeFiles,
                                        pluginIdentifier: staged.dylibURL.deletingPathExtension().lastPathComponent,
                                        dylibURL: staged.dylibURL, plistURL: staged.plistURL,
                                        generatedPlist: filterData, workspaceURL: staged.workspaceURL)
            } catch {
                try? FileManager.default.removeItem(at: staged.workspaceURL)
                throw error
            }
        default:
            throw PluginInstallError.unsupportedInput
        }
    }

    private func validateMachO(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = Array(try handle.read(upToCount: 4) ?? Data())
        let magics: [[UInt8]] = [[0xFE,0xED,0xFA,0xCE], [0xCE,0xFA,0xED,0xFE],
                                 [0xFE,0xED,0xFA,0xCF], [0xCF,0xFA,0xED,0xFE],
                                 [0xCA,0xFE,0xBA,0xBE], [0xBE,0xBA,0xFE,0xCA],
                                 [0xCA,0xFE,0xBA,0xBF], [0xBF,0xBA,0xFE,0xCA]]
        guard magics.contains(bytes) else { throw PluginInstallError.invalidMachO }
    }

    private func validateFilterPlist(_ data: Data) throws {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let filter = root["Filter"] as? [String: Any], !filter.isEmpty else {
            throw PluginInstallError.invalidFilterPlist
        }
    }

    /// Generates an ElleKit-compatible Filter plus FilterKit management metadata.
    /// No author/version is fabricated when the source does not provide one.
    private func generatedFilter(_ bundleID: String, dylibName: String) throws -> Data {
        let stem = URL(fileURLWithPath: dylibName).deletingPathExtension().lastPathComponent
        let stableSuffix = ([bundleID, stem].joined(separator: ".").lowercased())
            .unicodeScalars.map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-"
                    ? Character(scalar) : "-"
            }
        let suffix = String(stableSuffix).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        let identifier = "com.filterkit.native.\(suffix)"
        let root: [String: Any] = [
            "Name": stem,
            "Identifier": identifier,
            "Filter": ["Bundles": [bundleID]],
            "FilterKit": [
                "Managed": true,
                "SchemaVersion": 1,
                "Identifier": identifier,
                "InstallationType": "Native",
                "OriginalPlist": false,
                "SourceDylib": dylibName,
                "TargetBundleIdentifier": bundleID
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
}
