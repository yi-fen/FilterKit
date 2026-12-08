import Foundation

/// Ownership is deliberately tri-state-plus-ambiguous. Unknown must never be treated as unowned.
public enum DeploymentFileOwnership: Sendable, Equatable {
    case ownedByPackage(String)
    case ownedByFilterKit(transactionID: UUID)
    case unowned
    case ambiguous([String])
    case unknown
}

public protocol DpkgFileOwnershipProviding: Sendable {
    func ownership(of absolutePath: String) async -> DeploymentFileOwnership
}

/// Parsed output from `dpkg-query -S -- <path>`. This parser does not execute a shell or command.
/// Callers must obtain the output through a trusted package-manager integration.
public struct DpkgQueryOwnershipParser: Sendable {
    public init() {}

    public func owners(in output: String, for absolutePath: String, querySucceeded: Bool) -> DeploymentFileOwnership {
        guard querySucceeded, absolutePath.hasPrefix("/"), !absolutePath.contains("\0"),
              !absolutePath.split(separator: "/").contains("..") else { return .unknown }
        let expected = URL(fileURLWithPath: absolutePath).standardizedFileURL.path
        var packages = Set<String>()
        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let separator = rawLine.range(of: ": ", options: .backwards) else { continue }
            let packageField = rawLine[..<separator.lowerBound]
            let pathField = rawLine[separator.upperBound...]
            guard !packageField.isEmpty else { continue }
            let reportedPath = String(pathField)
            guard reportedPath.hasPrefix("/"),
                  URL(fileURLWithPath: reportedPath).standardizedFileURL.path == expected else { continue }
            // Package names are the first field; optional architecture suffix is retained as identity.
            packages.insert(String(packageField))
        }
        if packages.isEmpty { return .unowned }
        if packages.count == 1, let package = packages.first { return .ownedByPackage(package) }
        return .ambiguous(packages.sorted())
    }
}

public struct FilterKitOwnedFileClaim: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let absolutePath: String
    public let transactionID: UUID
    public let sha256: String
    public let createdAt: Date

    public init(id: UUID = UUID(), absolutePath: String, transactionID: UUID, sha256: String, createdAt: Date = Date()) {
        self.id = id; self.absolutePath = absolutePath; self.transactionID = transactionID
        self.sha256 = sha256; self.createdAt = createdAt
    }
}

/// In-memory ownership policy. Persistence/transport is intentionally supplied by the privileged
/// backend; a claim is accepted only for an absolute normalized path and a SHA-256 digest.
public struct FilterKitOwnershipPolicy: Sendable {
    public init() {}

    public func mayCreate(at path: String, existingOwnership: DeploymentFileOwnership) -> Bool {
        guard isNormalizedAbsolutePath(path) else { return false }
        return existingOwnership == .unowned
    }

    public func mayReplace(at path: String, existingOwnership: DeploymentFileOwnership,
                           expectedTransactionID: UUID, claim: FilterKitOwnedFileClaim?) -> Bool {
        guard isNormalizedAbsolutePath(path), let claim,
              claim.absolutePath == path, claim.transactionID == expectedTransactionID,
              claim.sha256.count == 64, claim.sha256.allSatisfy({ $0.isHexDigit }) else { return false }
        return existingOwnership == .ownedByFilterKit(transactionID: expectedTransactionID)
    }

    private func isNormalizedAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("\0") && !path.split(separator: "/").contains("..") &&
        URL(fileURLWithPath: path).standardizedFileURL.path == path
    }
}

public struct DpkgOwnershipQueryResult: Sendable, Equatable {
    public let output: String
    public let succeeded: Bool
    public init(output: String, succeeded: Bool) { self.output = output; self.succeeded = succeeded }
}

/// Adapter point for the trusted APT/DPKG integration. The provider itself never spawns a shell.
public struct DpkgOwnershipSnapshotProvider: DpkgFileOwnershipProviding {
    private let query: @Sendable (String) async -> DpkgOwnershipQueryResult
    private let parser: DpkgQueryOwnershipParser

    public init(parser: DpkgQueryOwnershipParser = .init(),
                query: @escaping @Sendable (String) async -> DpkgOwnershipQueryResult) {
        self.parser = parser; self.query = query
    }

    public func ownership(of absolutePath: String) async -> DeploymentFileOwnership {
        let result = await query(absolutePath)
        return parser.owners(in: result.output, for: absolutePath, querySucceeded: result.succeeded)
    }
}
