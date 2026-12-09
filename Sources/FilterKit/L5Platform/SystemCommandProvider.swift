import Foundation

/// Produces command paths from the same dynamic jbroot mapping used by the
/// injection-directory resolver. Existence is checked by the persona-99 executor,
/// not by the sandboxed app process.
public struct SystemCommandProvider {
    private let paths: JailbreakPathProvider

    public init(paths: JailbreakPathProvider = .init()) {
        self.paths = paths
    }

    public func candidates(named name: String) -> [String] {
        guard !name.isEmpty, !name.contains("/") else { return [] }
        let logicalCandidates = ["/usr/bin/\(name)", "/usr/sbin/\(name)", "/bin/\(name)", "/sbin/\(name)"]
        var seen = Set<String>()
        return logicalCandidates.compactMap { logical in
            guard let resolved = paths.resolve(logical), seen.insert(resolved.physicalPath).inserted else { return nil }
            return resolved.physicalPath
        }
    }
}
