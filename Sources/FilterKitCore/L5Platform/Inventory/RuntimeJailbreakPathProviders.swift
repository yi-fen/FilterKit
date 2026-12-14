import Foundation
import FilterKitRuntimeBridge

public enum RuntimeJailbreakPathProviders {
    public static func rootHideJBRoot() -> String? {
        guard let value = fk_roothide_jbroot_root() else { return nil }
        return String(validatingCString: value)
    }

    public static func rootHidePath(for path: String) -> String? {
        path.withCString { pointer in
            guard let value = fk_roothide_jbroot_path(pointer) else { return nil }
            return String(validatingCString: value)
        }
    }

    /// Rootless-v2/RootHide loader contract: a `.jbroot` symlink can be placed beside
    /// the Mach-O, allowing @loader_path/.jbroot relocation without assuming /var/jb.
    public static func executableAdjacentJBRoot() -> String? {
        guard var directory = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        for _ in 0..<7 {
            let candidate = directory.appendingPathComponent(".jbroot", isDirectory: true)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
                let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    return resolved.path
                }
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return nil
    }

    public static func librootJBRoot() -> String? {
        guard let value = fk_libroot_jbroot_prefix() else { return nil }
        return String(validatingCString: value)
    }
}
