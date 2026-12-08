import Foundation

/// Resolves a path relative to a jailbreak root. Implementations must not imply write privilege.
public protocol JailbreakPathProviding: Sendable {
    var source: PathResolutionSource { get }
    func resolve(relativePath: String) -> PathResolutionResult?
}

/// Filesystem access is deliberately checked separately from path translation.
public protocol PathAccessChecking: Sendable {
    func inspect(path: String) -> PathAccessReport
}
