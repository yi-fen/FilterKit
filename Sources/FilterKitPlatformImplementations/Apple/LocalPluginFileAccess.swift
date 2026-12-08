import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct LocalPluginFileAccess: PluginFileAccessing {
    public init() {}
    public func read(_ url: URL) throws -> Data { try Data(contentsOf: url, options: [.mappedIfSafe]) }
    public func readPrefix(_ url: URL, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: max(0, count)) ?? Data()
    }
    public func openReadOnlyRegularFile(_ url: URL) throws -> OpenedPluginFile {
        let descriptor = url.path.withCString { path in
            open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard descriptor >= 0 else { throw PluginFileAccessError.cannotOpenRegularFile }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_size >= 0 else {
            _ = close(descriptor)
            throw PluginFileAccessError.cannotOpenRegularFile
        }
        return OpenedPluginFile(descriptor: descriptor, byteCount: UInt64(metadata.st_size))
    }
    public func closeFileDescriptor(_ descriptor: Int32) { _ = close(descriptor) }
    public func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    public func writeTemporary(_ data: Data, filename: String) throws -> URL {
        let safe = URL(fileURLWithPath: filename).lastPathComponent
        guard !safe.isEmpty, safe == filename else { throw PluginFileAccessError.unsafeFilename }
        // Isolate each staged payload in its own disk-backed workspace. This prevents
        // concurrent imports from sharing a mutable directory and makes cleanup scoped.
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKitImport", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let destination = workspace.appendingPathComponent(safe)
        do {
            try data.write(to: destination, options: [.atomic])
            return destination
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }
    public func removeTemporary(_ url: URL) {
        removeTemporaryWorkspace(at: url.deletingLastPathComponent())
    }

    public func removeTemporaryWorkspace(at url: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilterKitImport", isDirectory: true).standardizedFileURL
        let workspace = url.standardizedFileURL
        guard workspace.deletingLastPathComponent() == root,
              workspace.lastPathComponent.range(of: "^[A-Fa-f0-9-]{36}$", options: .regularExpression) != nil else { return }
        try? FileManager.default.removeItem(at: workspace)
    }
}
