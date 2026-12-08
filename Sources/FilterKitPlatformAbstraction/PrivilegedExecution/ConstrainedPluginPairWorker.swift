import Foundation
import FilterKitCore

/// Narrow operation vocabulary for a privileged worker. There is intentionally no command,
/// executable, shell, arbitrary file read/write, or caller-selected chmod/chown operation.
public enum PluginPairWorkerOperation: String, Codable, Sendable {
    case handshake
    case preparePair
    case publishPair
    case verifyPair
    case rollbackPair
}

public struct PluginPairWorkerRequest: Codable, Sendable, Equatable {
    public let transactionID: UUID
    public let operation: PluginPairWorkerOperation
    public let environment: String
    public let deploymentRoot: String
    public let dylibFilename: String
    public let plistFilename: String
    public let stagedDylibPath: String
    public let stagedPlistPath: String
    public let destinationDirectory: String

    public init(transactionID: UUID, operation: PluginPairWorkerOperation, environment: String,
                deploymentRoot: String, dylibFilename: String, plistFilename: String,
                stagedDylibPath: String, stagedPlistPath: String, destinationDirectory: String) {
        self.transactionID = transactionID; self.operation = operation; self.environment = environment
        self.deploymentRoot = deploymentRoot; self.dylibFilename = dylibFilename; self.plistFilename = plistFilename
        self.stagedDylibPath = stagedDylibPath; self.stagedPlistPath = stagedPlistPath
        self.destinationDirectory = destinationDirectory
    }
}

public protocol ConstrainedPluginPairWorker: Sendable {
    func perform(_ request: PluginPairWorkerRequest) async throws -> String
}

/// Implemented by the authenticated IPC boundary. Authorization must bind the peer identity,
/// transaction ID, staging files and exact destination pair; a UI-provided boolean is not sufficient.
public protocol PluginPairWorkerRequestAuthorizing: Sendable {
    func authorize(_ request: PluginPairWorkerRequest) async -> Bool
}

public enum PluginPairWorkerRequestError: Error, Sendable, Equatable {
    case unauthorized
    case invalidEnvironment
    case invalidRoot
    case invalidFilenamePair
    case pathEscapesDeploymentRoot
}

/// Shared request validator used on both sides of a future authenticated IPC boundary.
public struct PluginPairWorkerRequestValidator: Sendable {
    public init() {}

    public func validate(_ request: PluginPairWorkerRequest) throws {
        guard request.environment == "rootless" || request.environment == "roothide" else {
            throw PluginPairWorkerRequestError.invalidEnvironment
        }
        guard isAbsoluteNormalized(request.deploymentRoot), isAbsoluteNormalized(request.destinationDirectory),
              request.destinationDirectory == request.deploymentRoot || request.destinationDirectory.hasPrefix(request.deploymentRoot.hasSuffix("/") ? request.deploymentRoot : request.deploymentRoot + "/") else {
            throw PluginPairWorkerRequestError.invalidRoot
        }
        guard validFilename(request.dylibFilename, suffix: ".dylib"),
              validFilename(request.plistFilename, suffix: ".plist"),
              URL(fileURLWithPath: request.dylibFilename).deletingPathExtension().lastPathComponent == URL(fileURLWithPath: request.plistFilename).deletingPathExtension().lastPathComponent else {
            throw PluginPairWorkerRequestError.invalidFilenamePair
        }
        guard isAbsoluteNormalized(request.stagedDylibPath), isAbsoluteNormalized(request.stagedPlistPath) else {
            throw PluginPairWorkerRequestError.pathEscapesDeploymentRoot
        }
    }

    private func validFilename(_ value: String, suffix: String) -> Bool {
        !value.isEmpty && value == URL(fileURLWithPath: value).lastPathComponent &&
        value.hasSuffix(suffix) && !value.contains("..") && !value.contains("\0")
    }
    private func isAbsoluteNormalized(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.contains("\0") && !value.split(separator: "/").contains("..") &&
        URL(fileURLWithPath: value).standardizedFileURL.path == value
    }
}
