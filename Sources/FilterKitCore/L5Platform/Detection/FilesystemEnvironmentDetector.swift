import Foundation

/// Evidence-based detection aligned with the project's Dopamine Rootless and RootHide
/// 2.x/3.x source snapshots. A jbroot prefix alone does not identify the environment.
public struct FilesystemEnvironmentDetector: JailbreakEnvironmentDetecting {
    public typealias RootProvider = @Sendable () -> String?
    private let rootProvider: RootProvider
    private let rootHideRootProvider: RootProvider
    private let executableJBRootProvider: RootProvider
    private let isDirectory: @Sendable (String) -> Bool
    private let isRegularFile: @Sendable (String) -> Bool
    private let isSymbolicLink: @Sendable (String) -> Bool

    public init(rootProvider: @escaping RootProvider = { nil },
                rootHideRootProvider: @escaping RootProvider = { nil },
                executableJBRootProvider: @escaping RootProvider = { RuntimeJailbreakPathProviders.executableAdjacentJBRoot() },
                isDirectory: @escaping @Sendable (String) -> Bool = { path in
                    var flag: ObjCBool = false
                    return FileManager.default.fileExists(atPath: path, isDirectory: &flag) && flag.boolValue
                },
                isRegularFile: @escaping @Sendable (String) -> Bool = { path in
                    if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { return false }
                    guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
                    return (a[.type] as? FileAttributeType) == .typeRegular
                },
                isSymbolicLink: @escaping @Sendable (String) -> Bool = { path in
                    return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
                }) {
        self.rootProvider = rootProvider; self.rootHideRootProvider = rootHideRootProvider
        self.executableJBRootProvider = executableJBRootProvider
        self.isDirectory = isDirectory; self.isRegularFile = isRegularFile; self.isSymbolicLink = isSymbolicLink
    }

    public func detect() -> EnvironmentDetectionResult {
        let candidates = [rootHideRootProvider(), rootProvider(), executableJBRootProvider()].compactMap(validAbsolutePath)
        let rootHideMarkerRoot = candidates.first { isRegularFile(resolve($0, "/basebin/.version-roothide")) }
        let rootHideHooksRoot = candidates.first { isRegularFile(resolve($0, "/basebin/roothidehooks.dylib")) }
        let rootHideRuntimeRoot = candidates.first { isRegularFile(resolve($0, "/basebin/libroothider.dylib")) }
        let rootlessRelocatedRoot = candidates.first {
            hasRootlessBootstrapLayout($0) && isRegularFile(resolve($0, "/basebin/rootlesshooks.dylib"))
                && !isRegularFile(resolve($0, "/basebin/roothidehooks.dylib"))
        }

        if let rootHideMarkerRoot {
            return .init(environment: .rootHide, evidence: [resolve(rootHideMarkerRoot, "/basebin/.version-roothide")])
        }
        if let rootHideHooksRoot {
            return .init(environment: .rootHide, evidence: [resolve(rootHideHooksRoot, "/basebin/roothidehooks.dylib")])
        }
        if let rootHideRuntimeRoot {
            return .init(environment: .rootHide, evidence: [resolve(rootHideRuntimeRoot, "/basebin/libroothider.dylib")])
        }
        if let rootlessRelocatedRoot {
            return .init(environment: .rootless, evidence: [
                resolve(rootlessRelocatedRoot, "/basebin/rootlesshooks.dylib"),
                resolve(rootlessRelocatedRoot, "/usr/lib/TweakInject"),
                resolve(rootlessRelocatedRoot, "/usr/bin/dpkg"), resolve(rootlessRelocatedRoot, "/etc/apt")
            ])
        }
        if !isSymbolicLink("/var/jb"), hasRootlessBootstrapLayout("/var/jb") {
            return .init(environment: .rootless, evidence: [
                "/var/jb/usr/lib/TweakInject", "/var/jb/usr/bin/dpkg", "/var/jb/etc/apt"
            ])
        }
        return .init(environment: .unknown, evidence: [
            "证据不足：libroot/jbroot 路径本身不能区分 Rootless 与 RootHide。",
            "需要 RootHide BaseBin 标记/roothidehooks，Dopamine Rootless relocated hook，或完整的 /var/jb Rootless 布局。"
        ])
    }

    private func hasRootlessBootstrapLayout(_ root: String) -> Bool {
        isDirectory(resolve(root, "/usr/lib/TweakInject")) && isRegularFile(resolve(root, "/usr/bin/dpkg"))
            && isDirectory(resolve(root, "/etc/apt"))
    }


    private func resolve(_ root: String, _ logical: String) -> String {
        URL(fileURLWithPath: (root == "/" ? "" : root) + logical).standardizedFileURL.path
    }
    private func validAbsolutePath(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/"), !path.contains("/../"), !path.hasSuffix("/..") else { return nil }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return normalized == "/" ? nil : normalized
    }
}
