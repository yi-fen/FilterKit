import Foundation

/// Resolves ownership only for artifacts already discovered in ElleKit's active
/// directory. The status + info/*.list index is primary; one batched dpkg-query -S
/// call is retained only as a compatibility fallback.
public enum DPKGPathOwnership: Sendable, Equatable {
    case owned(DPKGPackageMetadata)
    case notOwned
    case unknown
}

public struct DPKGPackageOwnershipResolver {
    private let commands: SystemCommandProvider
    private let executor: RootCommandExecutor
    private let databaseIndex: DPKGPackageDatabaseIndex

    public init(commands: SystemCommandProvider = .init(), executor: RootCommandExecutor = .init(),
                databaseIndex: DPKGPackageDatabaseIndex = .init()) {
        self.commands = commands
        self.executor = executor
        self.databaseIndex = databaseIndex
    }

    public func packagesOwning(paths: [String]) -> [String: DPKGPackageMetadata] {
        let uniquePaths = Array(Set(paths.filter { $0.hasPrefix("/") })).sorted()
        guard !uniquePaths.isEmpty else { return [:] }
        var indexed = databaseIndex.packagesOwning(paths: uniquePaths)
        let unresolvedPaths = uniquePaths.filter { indexed[$0] == nil }
        guard !unresolvedPaths.isEmpty else { return indexed }
        let candidates = commands.candidates(named: "dpkg-query")
        guard !candidates.isEmpty,
              let (_, output) = try? executor.runCaptureFirstAvailable(candidates, arguments: ["-S"] + unresolvedPaths) else {
            return indexed
        }

        let owners = Self.parseOwners(output)
        let packages = Array(Set(owners.values)).sorted()
        let database = databaseIndex
        guard !packages.isEmpty else { return indexed }
        let versionsByPackage: [String: String] = {
            let format = "-f=${binary:Package}\t${Version}\n"
            guard let (queryStatus, queryOutput) = try? executor.runCaptureFirstAvailable(
                candidates, arguments: ["-W", format] + packages), queryStatus == 0 else { return [:] }
            return Self.parsePackageVersions(queryOutput)
        }()
        var metadataByPackage: [String: DPKGPackageMetadata] = [:]
        for package in packages {
            let unqualified = package.split(separator: ":", maxSplits: 1).first.map(String.init) ?? package
            let version = versionsByPackage[package] ?? versionsByPackage[unqualified]
            let indexed = database.packageMetadata(identifier: package)
            metadataByPackage[package] = DPKGPackageMetadata(identifier: package,
                name: indexed?.name, version: version ?? indexed?.version,
                architecture: indexed?.architecture)
        }
        for (path, packageID) in owners where indexed[path] == nil {
            indexed[path] = metadataByPackage[packageID] ?? DPKGPackageMetadata(identifier: packageID)
        }
        return indexed
    }

    public func packageOwning(paths: [String]) -> DPKGPackageMetadata? {
        packagesOwning(paths: paths).sorted { $0.key < $1.key }.first?.value
    }

    /// A replacement decision must distinguish a confirmed unowned path from a
    /// failed dpkg-query. Query failure is never interpreted as permission to overwrite.
    public func ownership(of path: String) -> DPKGPathOwnership {
        guard path.hasPrefix("/") else { return .unknown }
        if let package = databaseIndex.packagesOwning(paths: [path])[path] {
            return .owned(package)
        }
        guard let executable = commands.candidates(named: "dpkg-query").first else { return .unknown }
        guard let (status, output) = try? executor.runCaptureFirstAvailable([executable], arguments: ["-S", path]) else {
            return .unknown
        }
        if status == 0, let package = Self.parseOwner(output) {
            let version: String? = {
                let format = "-f=${binary:Package}\t${Version}\n"
                guard let (queryStatus, queryOutput) = try? executor.runCaptureFirstAvailable(
                    [executable], arguments: ["-W", format, package]), queryStatus == 0 else { return nil }
                let values = Self.parsePackageVersions(queryOutput)
                return values[package] ?? values[package.split(separator: ":", maxSplits: 1).first.map(String.init) ?? package]
            }()
            let indexed = databaseIndex.packageMetadata(identifier: package)
            return .owned(DPKGPackageMetadata(identifier: package, name: indexed?.name,
                version: version ?? indexed?.version, architecture: indexed?.architecture))
        }
        // dpkg-query -S exits 1 for a path not present in the package database.
        if status == 1 { return .notOwned }
        return .unknown
    }

    /// dpkg-query -S output: `package[:architecture]: /absolute/path`.
    public static func parseOwners(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        var conflictedPaths = Set<String>()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = line.range(of: ": ") else { continue }
            let package = String(line[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
            let path = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !package.isEmpty, !package.contains("/"),
                  !package.lowercased().hasPrefix("diversion by "), path.hasPrefix("/") else { continue }
            let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
            if let previous = result[normalizedPath], previous != package {
                result.removeValue(forKey: normalizedPath)
                conflictedPaths.insert(normalizedPath)
            } else if !conflictedPaths.contains(normalizedPath) {
                result[normalizedPath] = package
            }
        }
        return result
    }

    public static func parsePackageVersions(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            let package = String(fields[0]).trimmingCharacters(in: .whitespaces)
            let version = String(fields[1]).trimmingCharacters(in: .whitespaces)
            guard !package.isEmpty else { continue }
            result[package] = version.isEmpty ? "" : version
        }
        return result
    }

    public static func parseOwner(_ output: String) -> String? {
        parseOwners(output).sorted { $0.key < $1.key }.first?.value
    }
}
