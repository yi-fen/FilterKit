import Foundation

public enum PathResolutionSource: String, Sendable, Equatable {
    case rootHideRuntimeSymbol
    case dopamineJailbreakRootSymbol
    case filesystemProbe
}

public struct PathResolutionResult: Sendable, Equatable {
    public let path: String
    public let source: PathResolutionSource
    public let verifiedAt: Date

    public init(path: String, source: PathResolutionSource, verifiedAt: Date = Date()) {
        self.path = path
        self.source = source
        self.verifiedAt = verifiedAt
    }
}

public enum PathResolutionError: Error, Sendable, Equatable {
    case invalidRelativePath
    case noProviderAvailable
    case providerReturnedInvalidPath
    case targetDoesNotExist
}

public struct PathAccessReport: Sendable, Equatable {
    public let exists: Bool
    public let readable: Bool
    public let writable: Bool

    public init(exists: Bool, readable: Bool, writable: Bool) {
        self.exists = exists
        self.readable = readable
        self.writable = writable
    }
}
