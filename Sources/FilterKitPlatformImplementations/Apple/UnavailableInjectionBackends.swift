import Foundation
import FilterKitPlatformAbstraction

/// Explicit fail-closed placeholders. They make absence of a verified privileged backend visible;
/// they do not pretend that a file was deployed or a DEB was installed.
public struct UnavailableInjectionDeployment: InjectionDeploymentProviding {
    public init() {}
    public func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String {
        throw BackendUnavailable.injectionHelper
    }
}
public struct UnavailablePackageInstaller: PackageInstalling {
    public init() {}
    public func installDeb(at url: URL) async throws -> String { throw BackendUnavailable.packageManager }
}
public enum BackendUnavailable: Error { case injectionHelper, packageManager }
