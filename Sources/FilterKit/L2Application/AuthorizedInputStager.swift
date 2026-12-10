import Foundation

/// Converts picker/provider URLs into stable app-container files before inspection.
/// This keeps security-scoped access and File Provider coordination at one boundary;
/// downstream ZIP, DEB and Mach-O parsers never reopen the original provider URL.
public struct AuthorizedInputStager {
    public init() {}

    public func stage(_ urls: [URL]) throws -> StagedAuthorizedInputs {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKit-Input-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        do {
            var staged: [URL] = []
            var copied = Set<String>()
            var companionNames = Set<String>()
            for source in urls {
                let destination = workspace.appendingPathComponent(source.lastPathComponent)
                if copied.contains(destination.lastPathComponent) {
                    // Only accept the exact companion already staged for this Dylib;
                    // unrelated same-name selections must never be silently aliased.
                    if companionNames.contains(destination.lastPathComponent) {
                        staged.append(destination)
                        continue
                    }
                    throw PluginInstallError.commandFailed("所选文件存在同名冲突：\(source.lastPathComponent)")
                }
                copied.insert(destination.lastPathComponent)
                try coordinatedCopy(source, to: destination)
                staged.append(destination)
                // A selected Dylib may have an unselected sibling Plist. Stage that
                // companion too so pair detection is independent of provider URLs.
                if source.pathExtension.lowercased() == "dylib" {
                    let sibling = source.deletingPathExtension().appendingPathExtension("plist")
                    let siblingDestination = workspace.appendingPathComponent(sibling.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: siblingDestination.path),
                       (try? coordinatedCopy(sibling, to: siblingDestination)) != nil {
                        copied.insert(siblingDestination.lastPathComponent)
                        companionNames.insert(siblingDestination.lastPathComponent)
                    }
                }
            }
            return StagedAuthorizedInputs(workspaceURL: workspace, urls: staged)
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    private func coordinatedCopy(_ source: URL, to destination: URL) throws {
        #if canImport(Darwin)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [.withoutChanges], error: &coordinationError) { readableURL in
            do {
                let values = try readableURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PluginInstallError.unsupportedInput
                }
                try FileManager.default.copyItem(at: readableURL, to: destination)
            } catch { copyError = error }
        }
        if let copyError { throw copyError }
        if let coordinationError { throw coordinationError }
        #else
        try FileManager.default.copyItem(at: source, to: destination)
        #endif
    }
}

public struct StagedAuthorizedInputs {
    public let workspaceURL: URL
    public let urls: [URL]
}
