import Foundation

public struct JailbreakPathContextFactory: Sendable {
    public typealias PathProvider = @Sendable () -> String?
    private let rootHideJBRoot: PathProvider
    private let librootJBRoot: PathProvider
    private let executableJBRoot: PathProvider
    private let isDirectory: @Sendable (String) -> Bool
    private let isRegularFile: @Sendable (String) -> Bool
    private let isSymbolicLinkProvider: @Sendable (String) -> Bool

    public init(rootHideJBRoot: @escaping PathProvider = { nil },
                librootJBRoot: @escaping PathProvider = { nil },
                executableJBRoot: @escaping PathProvider = { RuntimeJailbreakPathProviders.executableAdjacentJBRoot() },
                isDirectory: @escaping @Sendable (String) -> Bool = { path in
                    var flag: ObjCBool = false
                    return FileManager.default.fileExists(atPath: path, isDirectory: &flag) && flag.boolValue
                },
                isRegularFile: @escaping @Sendable (String) -> Bool = { path in
                    if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { return false }
                    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
                    return (attrs[.type] as? FileAttributeType) == .typeRegular
                },
                isSymbolicLink: @escaping @Sendable (String) -> Bool = { path in
                    (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
                }) {
        self.rootHideJBRoot = rootHideJBRoot; self.librootJBRoot = librootJBRoot
        self.executableJBRoot = executableJBRoot
        self.isDirectory = isDirectory; self.isRegularFile = isRegularFile
        self.isSymbolicLinkProvider = isSymbolicLink
    }

    public func make() -> JailbreakPathContext {
        let rootHidePath = valid(rootHideJBRoot())
        let librootPath = valid(librootJBRoot())
        let executablePath = valid(executableJBRoot())
        let candidates = [rootHidePath, librootPath, executablePath].compactMap { $0 }

        let validCandidates = candidates.filter(isDirectory)
        if let candidate = validCandidates.first(where: { isRegularFile($0 + "/basebin/.version-roothide") }) {
            let marker = candidate + "/basebin/.version-roothide"
            return .init(environment: .rootHide, jailbreakRoot: URL(fileURLWithPath: candidate),
                origin: origin(for: candidate, rootHidePath: rootHidePath, librootPath: librootPath),
                evidence: ["RootHide BaseBin version marker: \(marker)"])
        }
        if let candidate = validCandidates.first(where: { isRegularFile($0 + "/basebin/roothidehooks.dylib") }) {
            let hook = candidate + "/basebin/roothidehooks.dylib"
            return .init(environment: .rootHide, jailbreakRoot: URL(fileURLWithPath: candidate),
                origin: origin(for: candidate, rootHidePath: rootHidePath, librootPath: librootPath),
                evidence: ["Dopamine RootHide BaseBin hook: \(hook)"])
        }
        if let candidate = validCandidates.first(where: { isRegularFile($0 + "/basebin/libroothider.dylib") }) {
            let runtime = candidate + "/basebin/libroothider.dylib"
            return .init(environment: .rootHide, jailbreakRoot: URL(fileURLWithPath: candidate),
                origin: origin(for: candidate, rootHidePath: rootHidePath, librootPath: librootPath),
                evidence: ["RootHide BaseBin runtime: \(runtime)"])
        }
        if let candidate = validCandidates.first(where: {
            hasRootlessBootstrapLayout($0) && isRegularFile($0 + "/basebin/rootlesshooks.dylib")
                && !isRegularFile($0 + "/basebin/roothidehooks.dylib")
        }) {
            let hook = candidate + "/basebin/rootlesshooks.dylib"
            return .init(environment: .rootless, jailbreakRoot: URL(fileURLWithPath: candidate),
                origin: origin(for: candidate, rootHidePath: rootHidePath, librootPath: librootPath),
                evidence: ["Dopamine relocated Rootless BaseBin hook + complete bootstrap layout: \(hook)"])
        }

        if let path = librootPath, path == "/var/jb", !isSymbolicLinkProvider(path), hasRootlessBootstrapLayout(path) {
            return .init(environment: .rootless, jailbreakRoot: URL(fileURLWithPath: path),
                origin: .librootJBRootAPI, evidence: ["libroot jbroot prefix + complete /var/jb Rootless layout"])
        }
        if !isSymbolicLinkProvider("/var/jb"), hasRootlessBootstrapLayout("/var/jb") {
            return .init(environment: .rootless, jailbreakRoot: URL(fileURLWithPath: "/var/jb"),
                origin: .fixedVarJB, evidence: ["complete /var/jb Rootless layout"])
        }
        if let candidate = rootHidePath ?? librootPath ?? executablePath, isDirectory(candidate) {
            return .init(environment: .unknown, jailbreakRoot: URL(fileURLWithPath: candidate),
                origin: origin(for: candidate, rootHidePath: rootHidePath, librootPath: librootPath),
                evidence: ["已取得 jbroot/libroot/.jbroot 路径，但缺少 RootHide 专属 BaseBin 证据或 Rootless 完整布局"])
        }
        return .init(environment: .unknown, jailbreakRoot: nil, origin: .unknown,
            evidence: ["未取得可验证的 jbroot/libroot 路径及环境布局证据"])
    }

    private func hasRootlessBootstrapLayout(_ root: String) -> Bool {
        isDirectory(root + "/usr/lib/TweakInject") && isRegularFile(root + "/usr/bin/dpkg")
            && isDirectory(root + "/etc/apt")
    }

    private func origin(for candidate: String, rootHidePath: String?, librootPath: String?) -> JailbreakPathOrigin {
        if rootHidePath == candidate { return .rootHideJBRootAPI }
        if librootPath == candidate { return .librootJBRootAPI }
        return .executableJBRootLink
    }

    private func valid(_ value: String?) -> String? {
        guard let value, value.hasPrefix("/"), !value.contains("/../"), !value.hasSuffix("/..") else { return nil }
        return URL(fileURLWithPath: value).standardizedFileURL.path
    }
}
