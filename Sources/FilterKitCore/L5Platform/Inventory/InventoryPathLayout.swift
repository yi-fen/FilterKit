import Foundation

public enum JailbreakPathOrigin: String, Codable, Sendable { case rootHideJBRootAPI, librootJBRootAPI, executableJBRootLink, fixedVarJB, unknown }

public struct JailbreakPathContext: Equatable, Sendable {
    public let environment: JailbreakEnvironment
    public let jailbreakRoot: URL?
    public let origin: JailbreakPathOrigin
    public let evidence: [String]
    public init(environment: JailbreakEnvironment, jailbreakRoot: URL?, origin: JailbreakPathOrigin, evidence: [String]) {
        self.environment = environment; self.jailbreakRoot = jailbreakRoot; self.origin = origin; self.evidence = evidence
    }
}

public struct InventoryPathLayout: Sendable {
    public let context: JailbreakPathContext
    public init(context: JailbreakPathContext) { self.context = context }

    public var applicationSearchRoots: [ApplicationSearchRoot] {
        var roots: [ApplicationSearchRoot] = [
            .init(path: "/var/containers/Bundle/Application", layout: .applicationContainers, isSystem: false),
            .init(path: "/private/var/containers/Bundle/Application", layout: .applicationContainers, isSystem: false, isRequired: false),
            .init(path: "/Applications", layout: .flatApplications, isSystem: true),
            .init(path: "/System/Applications", layout: .flatApplications, isSystem: true, isRequired: false),
            .init(path: "/System/Library/CoreServices", layout: .flatApplications, isSystem: true, isRequired: false)
        ]
        if let root = context.jailbreakRoot?.path, context.environment == .rootless || context.environment == .rootHide {
            roots.append(.init(path: root + "/Applications", layout: .flatApplications, isSystem: false, isJailbreak: true, isRequired: false))
        }
        return roots
    }

    public var dpkgDatabaseDirectories: [URL] {
        var paths = ["/var/lib/dpkg", "/Library/dpkg", "/var/jb/var/lib/dpkg", "/var/jb/Library/dpkg"]
        if let root = context.jailbreakRoot?.path {
            paths.insert(root + "/var/lib/dpkg", at: 0)
            paths.insert(root + "/Library/dpkg", at: 1)
        }
        var seen = Set<String>()
        return paths.filter { seen.insert(URL(fileURLWithPath: $0).standardizedFileURL.path).inserted }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// ElleKit's canonical injection directory. The substrate path is only a compatibility
    /// alias and is not selected unless the canonical TweakInject directory is unavailable.
    public var injectionDirectories: [URL] {
        var paths: [String] = []
        if let root = context.jailbreakRoot?.path {
            paths.append(root + "/usr/lib/TweakInject")
            paths.append(root + "/Library/MobileSubstrate/DynamicLibraries")
        }
        paths.append(contentsOf: ["/var/jb/usr/lib/TweakInject", "/usr/lib/TweakInject",
                                  "/Library/MobileSubstrate/DynamicLibraries"])
        var seen = Set<String>()
        return paths.filter { seen.insert(URL(fileURLWithPath: $0).standardizedFileURL.path).inserted }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}
