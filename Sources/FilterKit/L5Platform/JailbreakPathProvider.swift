import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum JailbreakEnvironment: String, Sendable, Equatable {
    case rootless
    case rootHide
    case rootful
    case unknown
}

public enum PathResolutionSource: String, Sendable, Equatable {
    case libroothide
    case librootAPI
    case legacyRootlessFallback
    case rootfulFilesystem
}

public struct ResolvedJailbreakPath: Sendable, Equatable {
    public let logicalPath: String
    public let physicalPath: String
    public let environment: JailbreakEnvironment
    public let source: PathResolutionSource
}

/// Converts logical jailbreak paths to physical paths. Platform-specific symbols are
/// isolated here; application and execution layers never construct jailbreak prefixes.
public struct JailbreakPathProvider {
    public typealias Translator = @Sendable (String) -> String?

    private let librootTranslator: Translator?
    private let rootHideTranslator: Translator?
    private let rootfulEnabled: Bool
    private let allowLegacyRootlessFallback: Bool

    public init(librootTranslator: Translator? = JailbreakPathProvider.runtimeLibrootTranslator,
                rootHideTranslator: Translator? = JailbreakPathProvider.runtimeRootHideTranslator,
                rootfulEnabled: Bool = true,
                allowLegacyRootlessFallback: Bool = true) {
        self.librootTranslator = librootTranslator
        self.rootHideTranslator = rootHideTranslator
        self.rootfulEnabled = rootfulEnabled
        self.allowLegacyRootlessFallback = allowLegacyRootlessFallback
    }

    public func resolve(_ logicalPath: String) -> ResolvedJailbreakPath? {
        guard logicalPath.hasPrefix("/") else { return nil }

        if let translated = rootHideTranslator?(logicalPath), isUsablePath(translated) {
            return ResolvedJailbreakPath(logicalPath: logicalPath, physicalPath: normalized(translated),
                                         environment: .rootHide, source: .libroothide)
        }

        if let translated = librootTranslator?(logicalPath), isUsablePath(translated) {
            let normalizedPath = normalized(translated)
            let env: JailbreakEnvironment
            if normalizedPath == normalized(logicalPath) {
                env = .rootful
            } else if normalizedPath.hasPrefix("/var/jb/") || normalizedPath == "/var/jb" {
                env = .rootless
            } else {
                // A non-standard jbroot may be RootHide or another Rootless-v2 layout.
                // Keep the path usable without asserting an environment we cannot prove.
                env = .unknown
            }
            return ResolvedJailbreakPath(logicalPath: logicalPath, physicalPath: normalizedPath,
                                         environment: env,
                                         source: env == .rootful ? .rootfulFilesystem : .librootAPI)
        }

        if allowLegacyRootlessFallback {
            // libroot's own documented compatibility fallback for non-v2 bootstraps is
            // /var/jb. It is used only when the expected translated target exists.
            let fallback = URL(fileURLWithPath: "/var/jb").appendingPathComponent(String(logicalPath.dropFirst()))
                .standardizedFileURL.path
            if FileManager.default.fileExists(atPath: fallback) {
                return ResolvedJailbreakPath(logicalPath: logicalPath, physicalPath: fallback,
                                             environment: .rootless, source: .legacyRootlessFallback)
            }
        }

        if rootfulEnabled, FileManager.default.fileExists(atPath: logicalPath) {
            return ResolvedJailbreakPath(logicalPath: logicalPath, physicalPath: normalized(logicalPath),
                                         environment: .rootful, source: .rootfulFilesystem)
        }
        return nil
    }

    public static var runtimeLibrootTranslator: Translator? {
        #if canImport(Darwin)
        return { logicalPath in RuntimePathSymbols.rootlessPath(logicalPath) }
        #else
        return nil
        #endif
    }

    public static var runtimeRootHideTranslator: Translator? {
        #if canImport(Darwin)
        return { logicalPath in RuntimePathSymbols.rootHidePath(logicalPath) }
        #else
        return nil
        #endif
    }

    private func isUsablePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("/../") && !path.hasSuffix("/..")
    }

    private func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

#if canImport(Darwin)
private enum RuntimePathSymbols {
    private typealias RootHideFunction = @convention(c) (UnsafePointer<CChar>?) -> UnsafePointer<CChar>?
    private typealias PrefixFunction = @convention(c) () -> UnsafePointer<CChar>?
    private typealias LibrootPathFunction = @convention(c) (UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?) -> UnsafeMutablePointer<CChar>?

    nonisolated(unsafe) private static let handles: [UnsafeMutableRawPointer] = {
        let paths = [
            "@rpath/libroothide.dylib",
            "@loader_path/.jbroot/usr/lib/libroothide.dylib",
            "/usr/lib/libroothide.dylib",
            "/var/jb/usr/lib/libroothide.dylib",
            "@rpath/libroot.dylib",
            "/usr/lib/libroot.dylib",
            "/var/jb/usr/lib/libroot.dylib",
            "/usr/lib/libjailbreak.dylib",
            "/var/jb/usr/lib/libjailbreak.dylib"
        ]
        return [dlopen(nil, RTLD_NOW)].compactMap { $0 } + paths.compactMap { dlopen($0, RTLD_NOW) }
    }()

    private static func symbol(_ names: [String]) -> UnsafeMutableRawPointer? {
        for handle in handles {
            for name in names {
                if let result = dlsym(handle, name) { return result }
            }
        }
        return nil
    }

    static func rootHidePath(_ path: String) -> String? {
        guard let address = symbol(["jbroot"]) else { return nil }
        let function = unsafeBitCast(address, to: RootHideFunction.self)
        return path.withCString { input in
            guard let output = function(input), output.pointee != 0 else { return nil }
            let result = String(cString: output)
            // RootHide devkit stubs return the input unchanged on non-RootHide builds.
            guard URL(fileURLWithPath: result).standardizedFileURL.path != URL(fileURLWithPath: path).standardizedFileURL.path else { return nil }
            return result
        }
    }

    static func rootlessPath(_ path: String) -> String? {
        // Prefer the public custom converter when the active libroot dylib exports it.
        // libroot_dyn_jbrootpath itself is hidden in upstream builds and must not be
        // looked up with dlsym.
        if let address = symbol(["libroot_jbrootpath"]) {
            let function = unsafeBitCast(address, to: LibrootPathFunction.self)
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let converted = path.withCString { input in
                buffer.withUnsafeMutableBufferPointer { output in function(input, output.baseAddress) }
            }
            if let converted, converted.pointee != 0 { return String(cString: converted) }
        }

        if let address = symbol(["libroot_get_jbroot_prefix"]) {
            let function = unsafeBitCast(address, to: PrefixFunction.self)
            if let prefix = function() {
                let value = String(cString: prefix)
                return value.isEmpty ? path : append(value, path)
            }
        }
        return nil
    }

    private static func append(_ prefix: String, _ logicalPath: String) -> String {
        let base = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        return base + (logicalPath.hasPrefix("/") ? logicalPath : "/" + logicalPath)
    }
}
#endif
