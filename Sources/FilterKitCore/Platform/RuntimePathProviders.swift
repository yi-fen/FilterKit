import Foundation

/// Adapter for RootHide's `rootfs(const char *)` conversion.
/// Upstream documents this symbol as converting a rootfs-based path into a jbroot-based path.
/// The closure boundary keeps ABI/symbol loading out of the domain layer and makes availability explicit.
public struct RootHidePathProvider: JailbreakPathProviding {
    public let source: PathResolutionSource = .rootHideRuntimeSymbol
    private let convertRootFSToJBRoot: @Sendable (String) -> String?

    public init(convertRootFSToJBRoot: @escaping @Sendable (String) -> String?) {
        self.convertRootFSToJBRoot = convertRootFSToJBRoot
    }

    public func resolve(relativePath: String) -> PathResolutionResult? {
        guard let input = PathInput.normalizedRelativePath(relativePath),
              let converted = convertRootFSToJBRoot(input),
              PathInput.normalizedRelativePath(converted) != nil else { return nil }
        return PathResolutionResult(path: converted, source: source)
    }
}

/// Adapter for Dopamine/libjailbreak's `get_jbroot()` result.
/// It is usable only when the symbol is genuinely callable in the current process.
public struct LibJailbreakPathProvider: JailbreakPathProviding {
    public let source: PathResolutionSource = .dopamineJailbreakRootSymbol
    private let jailbreakRoot: @Sendable () -> String?

    public init(jailbreakRoot: @escaping @Sendable () -> String?) {
        self.jailbreakRoot = jailbreakRoot
    }

    public func resolve(relativePath: String) -> PathResolutionResult? {
        guard let root = jailbreakRoot(),
              root.hasPrefix("/"),
              !root.contains("\0"),
              let resolved = PathInput.append(root: root, relativePath: relativePath),
              PathInput.normalizedRelativePath(resolved) != nil else { return nil }
        return PathResolutionResult(path: resolved, source: source)
    }
}

/// Explicitly configured filesystem candidates are a fallback, not an environment detector.
/// Symlinks are canonicalized only after the candidate is confirmed to exist.
public struct FilesystemProbePathProvider: JailbreakPathProviding {
    public let source: PathResolutionSource = .filesystemProbe
    private let candidateRoots: [String]
    // FileManager is not Sendable, but this provider only performs read-only existence
    // probes through it and does not mutate shared state; the injected manager defaults to
    // the thread-safe shared instance. Mark the held reference explicitly unsafe-isolated.
    private nonisolated(unsafe) let fileManager: FileManager

    public init(candidateRoots: [String], fileManager: FileManager = .default) {
        self.candidateRoots = candidateRoots
        self.fileManager = fileManager
    }

    public func resolve(relativePath: String) -> PathResolutionResult? {
        guard PathInput.normalizedRelativePath(relativePath) != nil else { return nil }
        for root in candidateRoots where root.hasPrefix("/") {
            guard let candidate = PathInput.append(root: root, relativePath: relativePath),
                  fileManager.fileExists(atPath: candidate) else { continue }
            let canonical = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL.path
            return PathResolutionResult(path: canonical, source: source)
        }
        return nil
    }
}

public struct POSIXPathAccessChecker: PathAccessChecking {
    public init() {}

    public func inspect(path: String) -> PathAccessReport {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: path)
        guard exists else { return PathAccessReport(exists: false, readable: false, writable: false) }
        return PathAccessReport(
            exists: true,
            readable: manager.isReadableFile(atPath: path),
            writable: manager.isWritableFile(atPath: path)
        )
    }
}
