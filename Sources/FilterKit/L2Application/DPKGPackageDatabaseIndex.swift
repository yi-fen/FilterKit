import Foundation

/// Reads the active bootstrap's DPKG database. The status file supplies package
/// identity/name/version; info/*.list supplies package-to-installed-file ownership.
/// This mirrors Choicy's package/file association without relying on FilterKit's
/// installation entry point or a cached DEB receipt.
public struct DPKGPackageDatabaseIndex {
    private let databaseDirectoryURL: URL?
    private let fileManager: FileManager
    private let logicalTweakDirectory: String

    public init(databaseDirectoryURL: URL? = nil, fileManager: FileManager = .default,
                logicalTweakDirectory: String = "/usr/lib/TweakInject") {
        self.databaseDirectoryURL = databaseDirectoryURL
        self.fileManager = fileManager
        self.logicalTweakDirectory = URL(fileURLWithPath: logicalTweakDirectory).standardizedFileURL.path
    }

    private var databaseURL: URL? {
        if let databaseDirectoryURL { return databaseDirectoryURL }
        guard let resolved = JailbreakPathProvider(rootfulEnabled: false).resolve("/var/lib/dpkg") else { return nil }
        return URL(fileURLWithPath: resolved.physicalPath, isDirectory: true)
    }

    public func installedPackages() -> [String: DPKGPackageMetadata] {
        guard let databaseURL,
              let data = try? Data(contentsOf: databaseURL.appendingPathComponent("status")),
              let text = String(data: data, encoding: .utf8) else { return [:] }
        return Self.parseStatus(text)
    }

    public func packageMetadata(identifier: String) -> DPKGPackageMetadata? {
        let packages = installedPackages()
        if let exact = packages[identifier] { return exact }
        let unqualified = Self.unqualified(identifier)
        return packages[unqualified]
    }

    public func packagesOwning(paths: [String]) -> [String: DPKGPackageMetadata] {
        guard let databaseURL else { return [:] }
        let packages = installedPackages()
        guard !packages.isEmpty else { return [:] }
        let infoURL = databaseURL.appendingPathComponent("info", isDirectory: true)
        guard let files = try? fileManager.contentsOfDirectory(at: infoURL,
            includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [:] }

        let targets = paths.filter { $0.hasPrefix("/") }
        guard !targets.isEmpty else { return [:] }
        var targetsByRelativePath: [String: Set<String>] = [:]
        var exactTargets = Set<String>()
        let marker = logicalTweakDirectory + "/"
        for target in targets {
            let normalized = URL(fileURLWithPath: target).standardizedFileURL.path
            exactTargets.insert(normalized)
            if let range = normalized.range(of: marker, options: .backwards) {
                targetsByRelativePath[String(normalized[range.lowerBound...]), default: []].insert(normalized)
            }
        }

        var ownersByTarget: [String: Set<String>] = [:]
        for listURL in files where listURL.pathExtension == "list" {
            let filePackageID = listURL.deletingPathExtension().lastPathComponent
            let packageID = packages[filePackageID] != nil ? filePackageID : Self.unqualified(filePackageID)
            guard packages[packageID] != nil,
                  let contents = try? String(contentsOf: listURL, encoding: .utf8) else { continue }
            for raw in contents.split(whereSeparator: \.isNewline) {
                var listed = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                if listed.hasPrefix("./") { listed = "/" + String(listed.dropFirst(2)) }
                guard listed.hasPrefix("/") else { continue }
                let normalized = URL(fileURLWithPath: listed).standardizedFileURL.path
                if exactTargets.contains(normalized) {
                    ownersByTarget[normalized, default: []].insert(packageID)
                }
                if let range = normalized.range(of: marker, options: .backwards) {
                    let key = String(normalized[range.lowerBound...])
                    for target in targetsByRelativePath[key] ?? [] {
                        ownersByTarget[target, default: []].insert(packageID)
                    }
                }
            }
        }

        var result: [String: DPKGPackageMetadata] = [:]
        for (path, owners) in ownersByTarget where owners.count == 1 {
            if let owner = owners.first, let metadata = packages[owner] { result[path] = metadata }
        }
        // Ambiguous basename/path ownership is deliberately not guessed.
        return result
    }

    public static func parseStatus(_ text: String) -> [String: DPKGPackageMetadata] {
        var result: [String: DPKGPackageMetadata] = [:]
        for paragraph in text.components(separatedBy: "\n\n") {
            var fields: [String: String] = [:]
            var currentKey: String?
            for rawLine in paragraph.split(whereSeparator: \.isNewline) {
                let line = String(rawLine)
                if line.hasPrefix(" ") || line.hasPrefix("\t") {
                    if let key = currentKey { fields[key, default: ""] += "\n" + line }
                    continue
                }
                guard let colon = line.firstIndex(of: ":") else { currentKey = nil; continue }
                let key = String(line[..<colon])
                fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                currentKey = key
            }
            guard let package = fields["Package"], !package.isEmpty,
                  let state = fields["Status"]?.split(whereSeparator: \.isWhitespace).last,
                  !["not-installed", "config-files"].contains(String(state)) else { continue }
            result[package] = DPKGPackageMetadata(identifier: package,
                name: fields["Name"], version: fields["Version"], architecture: fields["Architecture"])
        }
        return result
    }

    public static func matchesInstalledPath(_ listedPath: String, target: String,
                                            logicalTweakDirectory: String = "/usr/lib/TweakInject") -> Bool {
        let listed = URL(fileURLWithPath: listedPath).standardizedFileURL.path
        let actual = URL(fileURLWithPath: target).standardizedFileURL.path
        if listed == actual { return true }
        let directory = URL(fileURLWithPath: logicalTweakDirectory).standardizedFileURL.path
        let suffix = directory + "/"
        guard let listedRange = listed.range(of: suffix, options: .backwards),
              let actualRange = actual.range(of: suffix, options: .backwards) else { return false }
        return String(listed[listedRange.lowerBound...]) == String(actual[actualRange.lowerBound...])
    }

    private static func unqualified(_ identifier: String) -> String {
        identifier.split(separator: ":", maxSplits: 1).first.map(String.init) ?? identifier
    }
}
