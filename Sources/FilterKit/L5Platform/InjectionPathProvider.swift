import Foundation

public struct InjectionDirectory: Sendable, Equatable {
    public let path: String
    public let logicalPath: String
    public let canonicalPath: String
    public let environment: JailbreakEnvironment
    public let layout: ElleKitLayout
    public let pathSource: PathResolutionSource
    public let compatibilityAlias: String?

    public init(path: String, logicalPath: String = "/usr/lib/TweakInject",
                canonicalPath: String? = nil, environment: JailbreakEnvironment,
                layout: ElleKitLayout = .tweakInject, pathSource: PathResolutionSource = .rootfulFilesystem,
                compatibilityAlias: String? = nil) {
        self.path = path
        self.logicalPath = logicalPath
        self.canonicalPath = canonicalPath ?? URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        self.environment = environment
        self.layout = layout
        self.pathSource = pathSource
        self.compatibilityAlias = compatibilityAlias
    }
}

/// Single public interface used by installation. It delegates path translation and
/// ElleKit layout discovery instead of embedding jailbreak-specific path candidates.
public struct InjectionPathProvider {
    private let resolver: ElleKitLayoutResolver

    public init(resolver: ElleKitLayoutResolver = .init()) {
        self.resolver = resolver
    }

    public func resolve() throws -> InjectionDirectory {
        let result = try resolver.resolve()
        return InjectionDirectory(path: result.physicalDirectory,
                                  logicalPath: result.logicalDirectory,
                                  canonicalPath: result.canonicalDirectory,
                                  environment: result.environment,
                                  layout: .tweakInject,
                                  pathSource: result.pathSource,
                                  compatibilityAlias: result.compatibilityAlias)
    }
}
