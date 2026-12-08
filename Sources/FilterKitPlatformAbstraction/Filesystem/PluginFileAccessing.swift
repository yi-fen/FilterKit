import Foundation

public protocol PluginFileAccessing: Sendable {
    func read(_ url: URL) throws -> Data
    func readPrefix(_ url: URL, count: Int) throws -> Data
    func openReadOnlyRegularFile(_ url: URL) throws -> OpenedPluginFile
    func closeFileDescriptor(_ descriptor: Int32)
    func fileExists(_ url: URL) -> Bool
    func writeTemporary(_ data: Data, filename: String) throws -> URL
    func removeTemporary(_ url: URL)
    func removeTemporaryWorkspace(at url: URL)
}

public extension PluginFileAccessing {
    func openReadOnlyRegularFile(_ url: URL) throws -> OpenedPluginFile {
        throw PluginFileAccessError.cannotOpenRegularFile
    }
    func closeFileDescriptor(_ descriptor: Int32) {}

    /// Compatibility implementation for file-access adapters that model temporary payloads
    /// as one isolated parent directory per item.
    func removeTemporaryWorkspace(at url: URL) {
        removeTemporary(url.appendingPathComponent(".workspace-cleanup"))
    }
}

public struct OpenedPluginFile: Sendable, Equatable {
    /// Process-local descriptor. An IPC implementation must transfer the descriptor itself
    /// (for example with a platform file-descriptor/Mach-handle transfer), never serialize this integer.
    public let descriptor: Int32
    public let byteCount: UInt64
    public init(descriptor: Int32, byteCount: UInt64) { self.descriptor = descriptor; self.byteCount = byteCount }
}

public enum PluginFileAccessError: Error, Sendable { case unsafeFilename, cannotOpenRegularFile }

public extension PluginFileAccessing {
    func readPrefix(_ url: URL, count: Int) throws -> Data { Data(try read(url).prefix(max(0, count))) }
}

/// Publishes a staged file into its final directory. Implementations must serialize operations
/// targeting the same destination and must never replace an existing file implicitly.
public protocol DeploymentFilePromoting: Sendable {
    func promote(stagedFile: URL, to destination: URL) throws -> DeploymentFilePromotionResult
}

public enum DeploymentFilePromotionResult: String, Sendable, Equatable {
    /// Same-volume no-replace hard-link publication followed by staged-name removal; contents are not copied.
    case atomicPublishWithoutCopy
    /// Cross-volume (or explicitly selected fallback) verified copy to a sibling temp file,
    /// followed by an atomic rename into the destination directory.
    case verifiedCopy
}

public enum DeploymentFilePromotionError: Error, Sendable, Equatable {
    case invalidSource
    case invalidDestination
    case destinationAlreadyExists
    case transferFailed
    case integrityCheckFailed
}
