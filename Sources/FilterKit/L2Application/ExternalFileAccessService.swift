import Foundation

/// Coordinates read access to user-selected files without copying them into an
/// intermediate workspace. Security-scoped access is owned by the presentation
/// entry point and must remain active for the duration of this call.
public struct ExternalFileAccessService {
    public init() {}

    /// Holds coordinated read access to every selected URL while `body` runs.
    /// The coordinated URLs are passed directly to inspection/installation.
    /// No source file is copied and no external location is ever written.
    public func withCoordinatedReads<T>(
        _ sourceURLs: [URL],
        perform body: ([URL]) throws -> T
    ) throws -> T {
        guard !sourceURLs.isEmpty else { throw PluginInstallError.unsupportedInput }
        return try coordinate(index: 0, urls: sourceURLs, perform: body)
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
