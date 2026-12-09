import Foundation

/// Resolves ownership only for artifacts already discovered in ElleKit's active
/// directory. One batched dpkg-query -S call avoids spawning a command per file.
public enum DPKGPathOwnership: Sendable, Equatable {
    case owned(DPKGPackageMetadata)
    case notOwned
    case unknown
}

public struct DPKGPackageOwnershipResolver {
    private let commands: SystemCommandProvider
    private let executor: RootCommandExecutor

    public init(commands: SystemCommandProvider = .init(), executor: RootCommandExecutor = .init()) {
        self.commands = commands
        self.executor = executor
    }

    public func packagesOwning(paths: [String]) -> [String: DPKGPackageMetadata] {
        let uniquePaths = Array(Set(paths.filter { $0.hasPrefix("/") })).sorted()
        guard !uniquePaths.isEmpty else { return [:] }
        let candidates = commands.candidates(named: "dpkg-query")
        guard !candidates.isEmpty,
              let (status, output) = try? executor.runCaptureFirstAvailable(candidates, arguments: ["-S"] + uniquePaths),
              status == 0 else { return [:] }

        let owners = Self.parseOwners(output)
        let packages = Array(Set(owners.values)).sorted()
        guard !packages.isEmpty else { return [:] }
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
            metadataByPackage[package] = DPKGPackageMetadata(identifier: package, version: version)
        }
        return owners.mapValues { metadataByPackage[$0] ?? DPKGPackageMetadata(identifier: $0) }
    }

    public func packageOwning(paths: [String]) -> DPKGPackageMetadata? {
        packagesOwning(paths: paths).sorted { $0.key < $1.key }.first?.value
    }

    /// A replacement decision must distinguish a confirmed unowned path from a
    /// failed dpkg-query. Query failure is never interpreted as permission to overwrite.
    public func ownership(of path: String) -> DPKGPathOwnership {
        guard path.hasPrefix("/"), let executable = commands.candidates(named: "dpkg-query").first else {
            return .unknown
        }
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
            return .owned(DPKGPackageMetadata(identifier: package, version: version))
        }
        // dpkg-query -S exits 1 for a path not present in the package database.
        if status == 1 { return .notOwned }
        return .unknown
    }

    /// dpkg-query -S output: `package[:architecture]: /absolute/path`.
    public static func parseOwners(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = line.range(of: ": ") else { continue }
            let package = String(line[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
            let path = String(line[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !package.isEmpty, !package.contains("/"),
                  !package.lowercased().hasPrefix("diversion by "), path.hasPrefix("/") else { continue }
            result[URL(fileURLWithPath: path).standardizedFileURL.path] = package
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
