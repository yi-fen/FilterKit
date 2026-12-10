import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum ElleKitLayout: String, Sendable, Equatable {
    case tweakInject
}

public struct ElleKitLayoutResolution: Sendable, Equatable {
    public let logicalDirectory: String
    public let physicalDirectory: String
    public let canonicalDirectory: String
    public let environment: JailbreakEnvironment
    public let pathSource: PathResolutionSource
    public let compatibilityAlias: String?
}

/// ElleKit's injector source uses /usr/lib/TweakInject as its iOS tweak directory.
/// MobileSubstrate/DynamicLibraries is treated as a compatibility symlink, not as a
/// second independent deployment target.
public struct ElleKitLayoutResolver {
    private let paths: JailbreakPathProvider
    private let fileManager: FileManager

    public init(paths: JailbreakPathProvider = .init(), fileManager: FileManager = .default) {
        self.paths = paths
        self.fileManager = fileManager
    }

    public func resolve() throws -> ElleKitLayoutResolution {
        // Upstream ElleKit Rootless launchd/Tweak.swift resolves the plugin directory
        // to /var/jb/usr/lib/TweakInject when present, otherwise to the resolved
        // /Library/MobileSubstrate/DynamicLibraries compatibility location.
        let primaryLogical = "/usr/lib/TweakInject"
        let compatibilityLogical = "/Library/MobileSubstrate/DynamicLibraries"
        let primary = paths.resolve(primaryLogical).flatMap { isDirectory($0.physicalPath) ? $0 : nil }
        let compatibility = paths.resolve(compatibilityLogical).flatMap { isDirectory($0.physicalPath) ? $0 : nil }
        // The upstream Rootless loader checks the jbroot TweakInject directory first
        // and otherwise uses the resolved MobileSubstrate compatibility directory.
        // On a proven Rootful mapping, prefer that compatibility location when it
        // exists; RootHide/Rootless keep the dynamically translated primary path.
        let selected: ResolvedJailbreakPath?
        if primary?.environment == .rootful, let compatibility {
            selected = compatibility
        } else {
            selected = primary ?? compatibility
        }
        guard let selected else { throw PluginInstallError.injectionDirectoryUnavailable }

        let canonical = URL(fileURLWithPath: selected.physicalPath).resolvingSymlinksInPath().standardizedFileURL.path
        let aliasLogical = [primaryLogical, compatibilityLogical].first(where: { $0 != selected.logicalPath })
        let alias = aliasLogical.flatMap { logical -> String? in
            guard let candidate = paths.resolve(logical), isSymlink(candidate.physicalPath) else { return nil }
            let aliasCanonical = URL(fileURLWithPath: candidate.physicalPath).resolvingSymlinksInPath().standardizedFileURL.path
            return aliasCanonical == canonical ? candidate.physicalPath : nil
        }

        return ElleKitLayoutResolution(logicalDirectory: selected.logicalPath,
                                       physicalDirectory: selected.physicalPath,
                                       canonicalDirectory: canonical,
                                       environment: selected.environment,
                                       pathSource: selected.source,
                                       compatibilityAlias: alias)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func isSymlink(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }
}
