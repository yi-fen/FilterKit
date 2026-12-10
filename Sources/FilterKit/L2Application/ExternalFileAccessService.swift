import Foundation

/// Owns the complete lifetime of user-selected external-file access.
/// External provider URLs are read-only inputs: they are never used as staging
/// destinations. Files are streamed into an app-owned temporary workspace while
/// the security scope and file coordination are active, then the caller operates
/// only on those local snapshots.
public struct ExternalFileAccessService {
    public init() {}

    /// Holds coordinated read access to every selected URL while `body` runs.
    /// This lower-level API is retained for callers that genuinely need provider
    /// URLs; installation entry points should use `withLocalSnapshots` instead.
    public func withCoordinatedReads<T>(
        _ sourceURLs: [URL],
        perform body: ([URL]) throws -> T
    ) throws -> T {
        guard !sourceURLs.isEmpty else { throw PluginInstallError.unsupportedInput }
        return try coordinate(index: 0, urls: sourceURLs, perform: body)
    }

    /// Acquires security scopes, coordinates reads, and snapshots selected files
    /// into a private temporary workspace. The workspace exists only for `body`
    /// and is removed on success or failure. Original provider files are untouched.
    public func withLocalSnapshots<T>(
        _ sourceURLs: [URL],
        perform body: ([URL]) throws -> T
    ) throws -> T {
        guard !sourceURLs.isEmpty else { throw PluginInstallError.unsupportedInput }

        #if canImport(Darwin)
        let scopedURLs = sourceURLs.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer {
            for (url, didStart) in scopedURLs where didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        #endif

        return try withCoordinatedReads(sourceURLs) { coordinatedURLs in
            let workspace = FileManager.default.temporaryDirectory
                .appendingPathComponent("FilterKit-Import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: workspace) }

            // Keep the original basenames so sibling Dylib/Plist pairing and
            // selected multi-file pairing retain their existing semantics.
            let names = coordinatedURLs.map { $0.lastPathComponent.lowercased() }
            guard Set(names).count == names.count else {
                throw PluginInstallError.commandFailed("所选文件存在同名项目，无法安全区分：请分批选择或先重命名")
            }

            var snapshots: [URL] = []
            snapshots.reserveCapacity(coordinatedURLs.count)
            for source in coordinatedURLs {
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PluginInstallError.commandFailed("所选项目不是普通文件：\(source.lastPathComponent)")
                }
                let destination = workspace.appendingPathComponent(source.lastPathComponent, isDirectory: false)
                try streamCopy(from: source, to: destination)
                snapshots.append(destination)
            }
            return try body(snapshots)
        }
    }

    private func streamCopy(from source: URL, to destination: URL) throws {
        let input: FileHandle
        do {
            input = try FileHandle(forReadingFrom: source)
        } catch {
            throw PluginInstallError.commandFailed(
                "无法读取所选文件“\(source.lastPathComponent)”：\(error.localizedDescription)"
            )
        }
        defer { try? input.close() }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw PluginInstallError.commandFailed("无法在 FilterKit 临时工作区创建文件：\(source.lastPathComponent)")
        }
        defer { try? output.close() }

        do {
            while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.synchronize()
        } catch {
            throw PluginInstallError.commandFailed(
                "复制所选文件到 FilterKit 临时工作区失败（\(source.lastPathComponent)）：\(error.localizedDescription)"
            )
        }
    }

    private func coordinate<T>(
        index: Int,
        urls: [URL],
        perform body: ([URL]) throws -> T
    ) throws -> T {
        guard index < urls.count else { return try body(urls) }
        let source = urls[index]

        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            var coordinatedURLs = urls
            coordinatedURLs[index] = coordinatedURL
            do {
                result = .success(try coordinate(index: index + 1, urls: coordinatedURLs, perform: body))
            } catch {
                result = .failure(error)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else {
            throw PluginInstallError.commandFailed("外部文件协调读取没有返回结果：\(source.lastPathComponent)")
        }
        return try result.get()
        #else
        return try coordinate(index: index + 1, urls: urls, perform: body)
        #endif
    }
}
