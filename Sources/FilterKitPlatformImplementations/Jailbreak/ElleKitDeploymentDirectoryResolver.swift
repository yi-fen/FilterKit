import Foundation

/// The deployment directory is resolved from the active jailbreak root/runtime API.
/// Merely finding a path never grants write permission or authorizes deployment.
public enum ElleKitDeploymentEnvironment: String, Sendable, Equatable {
    case rootless
    case rootHide
}

public struct ElleKitDeploymentDirectory: Sendable, Equatable {
    public let environment: ElleKitDeploymentEnvironment
    public let path: String
    public let resolution: String

    public init(environment: ElleKitDeploymentEnvironment, path: String, resolution: String) {
        self.environment = environment
        self.path = path
        self.resolution = resolution
    }
}

public enum ElleKitDeploymentDirectoryError: Error, Sendable, Equatable {
    case invalidJailbreakRoot
    case runtimePathUnavailable
    case deploymentDirectoryNotFound
}

/// Rootless follows the active ElleKit loader's directory preference: `usr/lib/TweakInject`
/// first, then the compatibility DynamicLibraries path. RootHide must use libroothide's
/// `jbroot()` conversion for `/Library/MobileSubstrate/DynamicLibraries`; it is not treated
/// as a Rootless layout with a different prefix.
public struct ElleKitDeploymentDirectoryResolver: Sendable {
    // FileManager is not declared Sendable on the current Foundation SDK. This resolver
    // performs read-only directory probing and shares no mutable state, so the injected
    // manager is held under nonisolated(unsafe).
    private nonisolated(unsafe) let fileManager: FileManager
    private let rootlessJailbreakRoot: @Sendable () -> String?
    private let rootHideJBRootPath: @Sendable (String) -> String?

    public init(
        fileManager: FileManager = .default,
        rootlessJailbreakRoot: @escaping @Sendable () -> String?,
        rootHideJBRootPath: @escaping @Sendable (String) -> String?
    ) {
        self.fileManager = fileManager
        self.rootlessJailbreakRoot = rootlessJailbreakRoot
        self.rootHideJBRootPath = rootHideJBRootPath
    }

    public func resolveRootless() throws -> ElleKitDeploymentDirectory {
        guard let root = rootlessJailbreakRoot(), root.hasPrefix("/"),
              !root.contains(".."), !root.contains("\0") else {
            throw ElleKitDeploymentDirectoryError.invalidJailbreakRoot
        }
        let candidates = [
            URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("usr/lib/TweakInject", isDirectory: true),
            URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("Library/MobileSubstrate/DynamicLibraries", isDirectory: true)
        ]
        for candidate in candidates {
            if isDirectory(candidate) {
                return ElleKitDeploymentDirectory(
                    environment: .rootless,
                    path: candidate.resolvingSymlinksInPath().standardizedFileURL.path,
                    resolution: candidate.lastPathComponent == "TweakInject" ? "ElleKit TweakInject directory" : "ElleKit compatibility DynamicLibraries directory"
                )
            }
        }
        throw ElleKitDeploymentDirectoryError.deploymentDirectoryNotFound
    }

    public func resolveRootHide() throws -> ElleKitDeploymentDirectory {
        guard let converted = rootHideJBRootPath("/Library/MobileSubstrate/DynamicLibraries"),
              converted.hasPrefix("/"), !converted.contains(".."), !converted.contains("\0") else {
            throw ElleKitDeploymentDirectoryError.runtimePathUnavailable
        }
        let candidate = URL(fileURLWithPath: converted, isDirectory: true).standardizedFileURL
        guard isDirectory(candidate) else { throw ElleKitDeploymentDirectoryError.deploymentDirectoryNotFound }
        return ElleKitDeploymentDirectory(
            environment: .rootHide,
            path: candidate.resolvingSymlinksInPath().standardizedFileURL.path,
            resolution: "RootHide libroothide jbroot() conversion"
        )
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectoryValue: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectoryValue) && isDirectoryValue.boolValue
    }
}
