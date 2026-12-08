import Foundation
import FilterKitPlatformAbstraction

/// Capability wrapper for Sileo's persona-99 spawn model. It intentionally exposes process
/// spawning only; deployment still goes through the authenticated FilterKit helper transaction.
public struct Persona99Capability: Sendable {
    private let spawner: any Persona99RootSpawner
    public init(spawner: any Persona99RootSpawner) { self.spawner = spawner }
    public func spawnRootCommand(_ executable: String, arguments: [String], environment: [String] = []) async throws -> Int32 {
        guard executable.hasPrefix("/"), !executable.contains("/../") else { throw Persona99Error.invalidExecutable }
        return try await spawner.spawnAsPersona99(executable: executable, arguments: arguments, environment: environment)
    }
}
public enum Persona99Error: Error, Sendable { case invalidExecutable }
