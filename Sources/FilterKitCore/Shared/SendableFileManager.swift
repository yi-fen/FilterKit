import Foundation

/// Wraps a non-Sendable `FileManager` so it can be stored inside Sendable types and
/// captured by `@Sendable` closures.
///
/// `FileManager` is safe to use concurrently; the `@unchecked Sendable` conformance
/// only relaxes actor isolation. It does not add extra data-race protection beyond the
/// thread safety guaranteed by the underlying file manager.
final class SendableFileManager: @unchecked Sendable {
    let fileManager: FileManager

    init(_ fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }
}
