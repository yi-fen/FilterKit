import Foundation

/// Converts logical bootstrap paths recorded by a package manager into physical
/// paths under the active jbroot. Paths already carrying the prefix are unchanged.
public struct JailbreakPackagePathMapper: Sendable {
    public let jailbreakRoot: URL?
    private let rootHidePathTranslator: (@Sendable (String) -> String?)?
    public init(jailbreakRoot: URL?, rootHidePathTranslator: (@Sendable (String) -> String?)? = nil) {
        self.jailbreakRoot = jailbreakRoot; self.rootHidePathTranslator = rootHidePathTranslator
    }

    public func physicalPath(for rawPath: String) -> String {
        let normalized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        guard let root = jailbreakRoot?.standardizedFileURL.path, root != "/",
              normalized != root, !normalized.hasPrefix(root + "/") else { return normalized }
        let bootstrapPrefixes = ["/usr/", "/Library/", "/etc/", "/bin/", "/sbin/", "/Applications/", "/rootfs/", "/.theos/"]
        guard bootstrapPrefixes.contains(where: { normalized.hasPrefix($0) }) else { return normalized }
        if let translated = rootHidePathTranslator?(normalized), translated.hasPrefix(root + "/"),
           translated != normalized { return URL(fileURLWithPath: translated).standardizedFileURL.path }
        return URL(fileURLWithPath: root + normalized).standardizedFileURL.path
    }
}
