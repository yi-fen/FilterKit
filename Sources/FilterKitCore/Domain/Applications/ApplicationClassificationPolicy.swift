import Foundation

/// Conservative classification based only on bundle-location evidence. Jailbreak layout
/// prefixes are deliberately not treated as proof that an application is an Apple system app.
public enum ApplicationClassificationPolicy {
    public static func classify(bundleURL: URL) -> (kind: ApplicationKind, evidence: ApplicationClassificationEvidence) {
        // Match the proven P2-45 fast path: classify from the LaunchServices URL
        // string only. Resolving symlinks for every installed app adds filesystem
        // lookups to the hot scan path and is not needed for bundle-root policy.
        let path = bundleURL.standardizedFileURL.path

        let systemRoots = [
            "/System/Applications/",
            "/System/Library/CoreServices/",
            "/System/Library/PrivateFrameworks/"
        ]
        if systemRoots.contains(where: path.hasPrefix) {
            return (.system, .systemApplicationsDirectory)
        }

        // These container roots occur across standard/rootful and rootless installations.
        // RootHide's jbroot and jailbreak app directories are intentionally not classified
        // as system or user solely from their prefix.
        let userRoots = [
            "/var/containers/Bundle/Application/",
            "/private/var/containers/Bundle/Application/",
            "/var/mobile/Containers/Bundle/Application/",
            "/private/var/mobile/Containers/Bundle/Application/"
        ]
        if userRoots.contains(where: path.hasPrefix) {
            return (.user, .userApplicationContainer)
        }
        return (.unknown, .insufficientPathEvidence)
    }
}
