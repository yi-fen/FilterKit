import Foundation

/// Scans only the known bundle roots and one/two directory levels. It does not crawl
/// app resources or data containers, avoiding expensive full-filesystem traversal.
public struct ApplicationBundleScanner: Sendable {
    private let fm: SendableFileManager
    public var fileManager: FileManager { fm.fileManager }

    public init(fileManager: FileManager = .default) {
        self.fm = SendableFileManager(fileManager)
    }

    public func scan(searchRoots: [ApplicationSearchRoot])
        -> (applications: [DiscoveredApplication], warnings: [String], complete: Bool) {
        var found: [String: DiscoveredApplication] = [:]
        var warnings: [String] = []
        var readableRoots = 0
        var seenRoots = Set<String>()
        for root in searchRoots {
            let normalized = root.url.resolvingSymlinksInPath().standardizedFileURL
            guard seenRoots.insert(normalized.path).inserted else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: normalized.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                if root.isRequired { warnings.append("必需应用目录不可访问或不存在：\(normalized.path)") }
                continue
            }
            do {
                let children = try fileManager.contentsOfDirectory(at: normalized,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                readableRoots += 1
                switch root.layout {
                case .flatApplications:
                    for child in children where child.pathExtension == "app" {
                        if let app = readApplication(at: child, root: root, warnings: &warnings) { merge(app, into: &found) }
                    }
                case .applicationContainers:
                    for container in children {
                        guard isRealDirectory(container) else { continue }
                        let bundles: [URL]
                        do {
                            bundles = try fileManager.contentsOfDirectory(at: container,
                                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                        } catch {
                            warnings.append("应用容器读取失败：\(container.path) · \(error.localizedDescription)")
                            continue
                        }
                        for bundle in bundles where bundle.pathExtension == "app" {
                            if let app = readApplication(at: bundle, root: root, warnings: &warnings) { merge(app, into: &found) }
                        }
                    }
                }
            } catch {
                warnings.append("应用目录读取失败：\(normalized.path) · \(error.localizedDescription)")
            }
        }
        return (found.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending },
                warnings, readableRoots > 0 && warnings.isEmpty)
    }

    /// Convenience for isolated tests and callers that already resolved flat roots.
    public func scan(bundleRoots: [URL]) -> (applications: [DiscoveredApplication], warnings: [String], complete: Bool) {
        scan(searchRoots: bundleRoots.map { .init(path: $0.path, layout: .flatApplications, isSystem: false) })
    }

    private func readApplication(at url: URL, root: ApplicationSearchRoot,
                                 warnings: inout [String]) -> DiscoveredApplication? {
        guard isRealDirectory(url) else { return nil }
        let infoURL = url.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            warnings.append("应用缺少可读取的 Info.plist：\(url.path)"); return nil
        }
        guard let bundleID = plist["CFBundleIdentifier"] as? String, Self.validBundleIdentifier(bundleID) else {
            warnings.append("应用 Info.plist 缺少有效 CFBundleIdentifier：\(url.path)"); return nil
        }
        let name = localizedName(bundleURL: url, info: plist) ?? bundleID
        return DiscoveredApplication(bundleIdentifier: bundleID, displayName: name, bundleURL: url.standardizedFileURL,
            version: plist["CFBundleVersion"] as? String, shortVersion: plist["CFBundleShortVersionString"] as? String,
            isSystemApplication: root.isSystem, isJailbreakApplication: root.isJailbreak)
    }

    private func localizedName(bundleURL: URL, info: [String: Any]) -> String? {
        let locale = Locale.current.identifier
        let candidates = [locale, locale.replacingOccurrences(of: "_", with: "-"), "en"]
        for language in candidates {
            let stringsURL = bundleURL.appendingPathComponent("\(language).lproj/InfoPlist.strings")
            if let data = try? Data(contentsOf: stringsURL),
               let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let value = (object["CFBundleDisplayName"] as? String) ?? (object["CFBundleName"] as? String),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
        }
        return (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
    }

    private func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func merge(_ app: DiscoveredApplication, into values: inout [String: DiscoveredApplication]) {
        guard let old = values[app.bundleIdentifier] else { values[app.bundleIdentifier] = app; return }
        // Keep the more specific provenance: system, then jailbreak bootstrap, then user container.
        if app.isSystemApplication || (!old.isSystemApplication && app.isJailbreakApplication) {
            values[app.bundleIdentifier] = app
        }
    }

    public static func validBundleIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 255, !value.hasPrefix("."), !value.hasSuffix("."), !value.contains("..") else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy {
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-").contains($0)
            }
        }
    }
}
