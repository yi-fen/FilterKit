import Foundation
import FilterKitCore
#if os(iOS) && canImport(FilterKitApplePrivateBridge)
import FilterKitApplePrivateBridge
#endif

/// Optional runtime bridge to libroothide. It never substitutes `/var/jb` or guesses a prefix.
/// The symbol must already be exported by the active RootHide runtime in this process.
public enum RootHideRuntimePathBridge {
    public static func convertJBRootPath(_ absolutePath: String) -> String? {
        guard absolutePath.hasPrefix("/"), !absolutePath.contains(".."), !absolutePath.contains("\0") else { return nil }
        #if os(iOS) && canImport(FilterKitApplePrivateBridge)
        return FKRootHideJBRootPath(absolutePath)
        #else
        return nil
        #endif
    }
}

public extension RootHideRuntimePathBridge {
    /// Creates the Core path provider backed by the active libroothide runtime symbol.
    static func makePathProvider() -> RootHidePathProvider {
        RootHidePathProvider { convertJBRootPath($0) }
    }
}
