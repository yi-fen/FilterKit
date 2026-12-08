import Foundation

/// A privileged implementation must authenticate its peer and perform an atomic, journaled
/// deployment. The app process must never silently substitute direct writes into jailbreak paths.
public protocol InjectionDeploymentProviding: Sendable {
    func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String
}

public protocol PackageInstalling: Sendable {
    func installDeb(at url: URL) async throws -> String
}
