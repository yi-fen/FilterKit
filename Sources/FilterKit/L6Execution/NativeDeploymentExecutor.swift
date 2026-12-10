import Foundation

/// The single Native execution boundary used by installation, association updates,
/// and uninstallation. A prepared context is scoped to one install batch only.
public struct NativeDeploymentExecutor {
    private let deployer: FileDeployer
    private let fileWriter: RootFileWriter

    public init(deployer: FileDeployer = .init(), fileWriter: RootFileWriter = .init()) {
        self.deployer = deployer
        self.fileWriter = fileWriter
    }

    public func prepare(into directory: InjectionDirectory) throws -> PreparedNativeDeployment {
        try deployer.prepare(into: directory)
    }

    public func deploy(dylib: URL, plistData: Data,
                       using prepared: PreparedNativeDeployment) throws -> NativeDeploymentReceipt {
        try deployer.deploy(dylib: dylib, plistData: plistData, using: prepared)
    }

    /// Compatibility entry point for standalone deployment callers.
    public func deploy(dylib: URL, plistData: Data, into directory: InjectionDirectory) throws -> [String] {
        try deployer.deploy(dylib: dylib, plistData: plistData, into: directory)
    }

    public func replaceConfiguration(_ data: Data, at destination: URL) throws {
        try fileWriter.replace(data, at: destination)
    }

    public func remove(installedPaths: [String], from directory: InjectionDirectory) throws {
        try deployer.remove(installedPaths: installedPaths, from: directory)
    }

    public func rollback(installedPaths: [String], using prepared: PreparedNativeDeployment) throws {
        try deployer.remove(installedPaths: installedPaths, using: prepared)
    }
}
