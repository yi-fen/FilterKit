import Foundation

/// Choicy-style DPKG index: status supplies package metadata; each info/*.list
/// supplies the package's installed files. Dylib ownership is resolved independently
/// from plist parsing and from any FilterKit installation record.
public enum DPKGFileOwnership: Sendable, Equatable {
    case owned(DPKGPackageMetadata)
    case notOwned
    case unknown
}

public struct DPKGPackageDatabaseIndex {
    private struct PackageRecord {
        let metadata: DPKGPackageMetadata
        let installed: Bool
    }

    private let databaseURL: URL?
    private let fileManager: FileManager

    public init(databaseURL: URL? = nil, fileManager: FileManager = .default) {
        self.databaseURL = databaseURL
        self.fileManager = fileManager
    }

    /// Builds the DPKG ownership map once for the complete discovered dylib set.
    /// This mirrors Choicy's one-time package scan instead of reopening every .list
    /// for every plugin row.
    public func ownerships(of dylibURLs: [URL], directory: InjectionDirectory) -> [String: DPKGFileOwnership] {
        let targets = Dictionary(dylibURLs.map { ($0.standardizedFileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        guard !targets.isEmpty else { return [:] }
        guard let database = resolvedDatabaseURL(),
              let packages = readPackages(at: database.appendingPathComponent("status")) else {
            return targets.mapValues { _ in .unknown }
        }
        let infoDirectory = database.appendingPathComponent("info", isDirectory: true)
        guard let files = try? fileManager.contentsOfDirectory(at: infoDirectory,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return targets.mapValues { _ in .unknown }
        }

        let targetRules = targets.mapValues { dylibURL -> (physical: String, canonical: String, suffixes: [String]) in
            let filename = dylibURL.lastPathComponent
            let logicalDirectory = directory.logicalPath.hasSuffix("/")
                ? String(directory.logicalPath.dropLast()) : directory.logicalPath
            let canonical = directory.canonicalPath.hasSuffix("/")
                ? directory.canonicalPath + filename : directory.canonicalPath + "/" + filename
            return (dylibURL.standardizedFileURL.path, canonical,
                    [logicalDirectory + "/" + filename,
                     "/usr/lib/TweakInject/" + filename,
                     "/Library/MobileSubstrate/DynamicLibraries/" + filename])
        }

        var ownersByTarget: [String: [String: DPKGPackageMetadata]] = [:]
        for listURL in files where listURL.pathExtension == "list" {
            let filename = listURL.deletingPathExtension().lastPathComponent
            let baseIdentifier = filename.split(separator: ":", maxSplits: 1).first.map(String.init) ?? filename
            guard let package = packages[filename] ?? packages[baseIdentifier], package.installed,
                  let contents = try? String(contentsOf: listURL, encoding: .utf8) else { continue }
            // The .list filename may carry an architecture suffix (package:arch).
            // Grouping identity must come from the Package field in status, not the
            // raw info filename, so one Package Identifier remains one package row.
            let metadata = DPKGPackageMetadata(identifier: package.metadata.identifier,
                name: package.metadata.name, version: package.metadata.version,
                author: package.metadata.author, architecture: package.metadata.architecture)

            for raw in contents.split(whereSeparator: \.isNewline) {
                let listedPath = URL(fileURLWithPath: String(raw).trimmingCharacters(in: .whitespacesAndNewlines))
                    .standardizedFileURL.path
                guard ["dylib", "plist"].contains(URL(fileURLWithPath: listedPath).pathExtension.lowercased()) else { continue }
                for (targetPath, rule) in targetRules {
                    let matches = listedPath == rule.physical || listedPath == rule.canonical
                        || rule.suffixes.contains { listedPath == $0 || listedPath.hasSuffix($0) }
                    if matches { ownersByTarget[targetPath, default: [:]][metadata.identifier] = metadata }
                }
            }
        }

        var result: [String: DPKGFileOwnership] = [:]
        for targetPath in targets.keys {
            let owners = ownersByTarget[targetPath] ?? [:]
            if owners.count == 1, let package = owners.values.first {
                result[targetPath] = .owned(package)
            } else if owners.isEmpty {
                result[targetPath] = .notOwned
            } else {
                result[targetPath] = .unknown
            }
        }
        return result
    }

    public func ownership(of dylibURL: URL, directory: InjectionDirectory) -> DPKGFileOwnership {
        ownerships(of: [dylibURL], directory: directory)[dylibURL.standardizedFileURL.path] ?? .unknown
    }

    public func packageOwning(dylibURL: URL, directory: InjectionDirectory) -> DPKGPackageMetadata? {
        if case .owned(let package) = ownership(of: dylibURL, directory: directory) { return package }
        return nil
    }

    private func resolvedDatabaseURL() -> URL? {
        if let databaseURL { return databaseURL }
        return JailbreakPathProvider(rootfulEnabled: false)
            .resolve("/var/lib/dpkg").map { URL(fileURLWithPath: $0.physicalPath, isDirectory: true) }
    }

    private func readPackages(at statusURL: URL) -> [String: PackageRecord]? {
        guard let text = try? String(contentsOf: statusURL, encoding: .utf8) else { return nil }
        var result: [String: PackageRecord] = [:]
        let normalizedText = text.replacingOccurrences(of: "\r\n", with: "\n")
        for paragraph in normalizedText.components(separatedBy: "\n\n") {
            var fields: [String: String] = [:]
            var currentKey: String?
            for line in paragraph.split(whereSeparator: \.isNewline).map(String.init) {
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    if let key = currentKey { fields[key, default: ""] += "\n" + line.trimmingCharacters(in: .whitespaces) }
                    continue
                }
                guard let separator = line.firstIndex(of: ":") else { currentKey = nil; continue }
                let key = String(line[..<separator])
                fields[key] = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
                currentKey = key
            }
            guard let identifier = fields["Package"], !identifier.isEmpty else { continue }
            let status = fields["Status"] ?? ""
            // The first status token may be install/hold/deinstall; the final token
            // is the actual dpkg state. Keep installed and partially configured states,
            // but exclude removed packages that only retain config files.
            let currentState = status.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
            let installed = status.isEmpty || !["not-installed", "config-files"].contains(currentState)
            result[identifier] = PackageRecord(metadata: DPKGPackageMetadata(
                identifier: identifier, name: fields["Name"], version: fields["Version"],
                author: fields["Author"], architecture: fields["Architecture"]), installed: installed)
        }
        return result
    }
}
