import Foundation

public struct PathResolver: Sendable {
    private let providers: [any JailbreakPathProviding]

    public init(providers: [any JailbreakPathProviding]) {
        self.providers = providers
    }

    public func resolve(relativePath: String) throws -> PathResolutionResult {
        guard PathInput.normalizedRelativePath(relativePath) != nil else {
            throw PathResolutionError.invalidRelativePath
        }
        for provider in providers {
            if let result = provider.resolve(relativePath: relativePath),
               PathInput.normalizedRelativePath(result.path) != nil {
                return result
            }
        }
        throw providers.isEmpty ? PathResolutionError.noProviderAvailable : PathResolutionError.providerReturnedInvalidPath
    }
}
