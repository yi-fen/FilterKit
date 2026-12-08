import Foundation

/// Bridge to Dopamine's supported-in-this-build libjailbreak client surface.
/// Implementations must bind the actual exported symbols and verify the running jailbreak ABI.
public protocol DopamineRootLeaseBridge: Sendable {
    func acquireRootLease() async throws
    func releaseRootLease() async throws
}

/// Bridge for the Sileo-style persona-99 child-process route (iOS 13+ where supported).
/// It creates a root-persona child; it does not change the calling app's own credentials.
public protocol Persona99RootSpawner: Sendable {
    func spawnAsPersona99(executable: String, arguments: [String], environment: [String]) async throws -> Int32
}
