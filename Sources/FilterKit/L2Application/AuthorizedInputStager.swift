import Foundation

/// A single authorized, coordinated input snapshot used throughout inspection and installation.
/// The original provider URL is never handed to privileged deployment code.
public struct StagedAuthorizedInput: Sendable {
    public let originalURL: URL
    public let primaryURL: URL
    public let companionURL: URL?
    public let workspaceURL: URL?
    let lease: WorkspaceLease?

    public var requiresCleanup: Bool { workspaceURL != nil }
}

/// Acquires security-scoped access once, coordinates the read, and creates one private snapshot.
/// Files already inside FilterKit-owned temporary workspaces are reused instead of copied again.
public struct AuthorizedInputStager {
    private let fileManager: FileManager
    private let temporaryDirectory: URL

    public init(fileManager: FileManager = .default,
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.fileManager = fileManager
        self.temporaryDirectory = temporaryDirectory.standardizedFileURL
    }

    public func stage(_ url: URL) throws -> StagedAuthorizedInput {
        let source = url.standardizedFileURL
        let ext = source.pathExtension.lowercased()
        guard ["deb", "zip", "dylib", "plist"].contains(ext) else {
            throw PluginInstallError.unsupportedInput
        }

        let companion = companionURL(for: source, extension: ext)
        #if canImport(Darwin)
        let scopedPrimary = source.startAccessingSecurityScopedResource()
        let scopedCompanion = companion?.startAccessingSecurityScopedResource() ?? false
        defer {
            if scopedCompanion, let companion { companion.stopAccessingSecurityScopedResource() }
            if scopedPrimary { source.stopAccessingSecurityScopedResource() }
        }
        #endif

        try validateRegularFile(source)
        if let companion { try validateRegularFile(companion) }

        // ZIPPluginStager output and this stager's output are app-owned immutable workspaces.
        // Reusing them avoids another full-file copy on nested inspection paths.
        if isFilterKitTemporaryFile(source), companion.map(isFilterKitTemporaryFile) ?? true {
            let lease = try WorkspaceLease.acquire(in: source.deletingLastPathComponent())
            return StagedAuthorizedInput(originalURL: url, primaryURL: source,
                                         companionURL: companion, workspaceURL: nil, lease: lease)
        }

        let workspace = temporaryDirectory
            .appendingPathComponent("FilterKit-Input-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: false)
        do {
            try writeWorkspaceMarker(in: workspace)
            let lease = try WorkspaceLease.acquire(in: workspace)
            let stagedPrimary = workspace.appendingPathComponent(source.lastPathComponent)
            try coordinatedCopy(from: source, to: stagedPrimary)
            var stagedCompanion: URL?
            if let companion {
                let destination = workspace.appendingPathComponent(companion.lastPathComponent)
                try coordinatedCopy(from: companion, to: destination)
                stagedCompanion = destination
            }
            return StagedAuthorizedInput(originalURL: url, primaryURL: stagedPrimary,
                                         companionURL: stagedCompanion, workspaceURL: workspace, lease: lease)
        } catch {
            try? fileManager.removeItem(at: workspace)
            throw error
        }
    }

    private func companionURL(for source: URL, extension ext: String) -> URL? {
        guard ext == "dylib" || ext == "plist" else { return nil }
        let other = source.deletingPathExtension()
            .appendingPathExtension(ext == "dylib" ? "plist" : "dylib")
        return fileManager.fileExists(atPath: other.path) ? other : nil
    }

    private func validateRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PluginInstallError.unsupportedInput
        }
    }

    private static let workspaceMarkerName = ".filterkit-workspace"
    private static let workspaceMarkerContents = "FilterKit Authorized Workspace v1\\n"

    /// Remove only expired, app-owned workspaces carrying our marker. This is safe
    /// to call at launch; active workspaces are protected by the age threshold.
    @discardableResult
    public func removeExpiredWorkspaces(olderThan age: TimeInterval = 24 * 60 * 60,
                                        now: Date = Date()) -> [URL] {
        guard let children = try? fileManager.contentsOfDirectory(
            at: temporaryDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var removed: [URL] = []
        for workspace in children {
            let name = workspace.lastPathComponent
            guard name.hasPrefix("FilterKit-Input-") || name.hasPrefix("FilterKit-ZIP-") else { continue }
            if WorkspaceLease.removeIfExpired(workspace, fileManager: fileManager, olderThan: age, now: now) {
                removed.append(workspace)
            }
        }
        return removed
    }

    private func isFilterKitTemporaryFile(_ url: URL) -> Bool {
        let source = url.standardizedFileURL
        let parent = source.deletingLastPathComponent()
        let root = temporaryDirectory.standardizedFileURL
        guard parent.deletingLastPathComponent() == root else { return false }
        let name = parent.lastPathComponent
        guard name.hasPrefix("FilterKit-Input-") || name.hasPrefix("FilterKit-ZIP-") else { return false }
        guard let values = try? parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return hasValidWorkspaceMarker(parent)
    }

    private func writeWorkspaceMarker(in workspace: URL) throws {
        let marker = workspace.appendingPathComponent(Self.workspaceMarkerName)
        try Data(Self.workspaceMarkerContents.utf8).write(to: marker, options: [.atomic])
    }

    private func hasValidWorkspaceMarker(_ workspace: URL) -> Bool {
        let marker = workspace.appendingPathComponent(Self.workspaceMarkerName)
        guard let values = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: marker),
              data == Data(Self.workspaceMarkerContents.utf8) else { return false }
        return true
    }

    private func coordinatedCopy(from source: URL, to destination: URL) throws {
        #if canImport(Darwin)
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
            do {
                try fileManager.copyItem(at: readableURL, to: destination)
                // A size check catches provider-side partial reads before the snapshot is used.
                let sourceSize = try readableURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let stagedSize = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard sourceSize == stagedSize else {
                    try? fileManager.removeItem(at: destination)
                    throw PluginInstallError.fileVerificationFailed(destination.path)
                }
            } catch { copyError = error }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        #else
        try fileManager.copyItem(at: source, to: destination)
        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let stagedSize = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard sourceSize == stagedSize else {
            try? fileManager.removeItem(at: destination)
            throw PluginInstallError.fileVerificationFailed(destination.path)
        }
        #endif
    }
}
