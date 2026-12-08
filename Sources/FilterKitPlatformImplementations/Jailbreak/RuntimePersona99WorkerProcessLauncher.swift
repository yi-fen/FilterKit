import Foundation
import FilterKitPlatformAbstraction
#if os(iOS) && canImport(FilterKitApplePrivateBridge)
import FilterKitApplePrivateBridge
import Darwin
#endif

/// Launches only a regular executable nested in the signed FilterKit app bundle. The C bridge
/// creates an inherited full-duplex AF_UNIX socket, applies Persona 99, bounds the response and reaps child.
/// A successful spawn is not treated as proof of trusted worker identity or deployment readiness.
public struct RuntimePersona99WorkerProcessLauncher: Persona99WorkerProcessLaunching {
    public init() {}

    public static func bundledWorkerURL() -> URL {
        Bundle.main.bundleURL.appendingPathComponent("Helpers/FilterKitPrivilegedWorker", isDirectory: false)
    }

    public func launch(workerURL: URL, requestFrame: Data) async throws -> Persona99WorkerLaunchResult {
        guard requestFrame.count >= 5, requestFrame.count <= PluginPairWorkerWireProtocol.maximumFrameSize + 4 else {
            throw Persona99WorkerLaunchError.frameTooLarge
        }
        #if os(iOS) && canImport(FilterKitApplePrivateBridge)
        let bundleRoot = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = workerURL.standardizedFileURL
        let resolved = candidate.resolvingSymlinksInPath()
        let path = resolved.path
        guard path.hasPrefix(bundleRoot.hasSuffix("/") ? bundleRoot : bundleRoot + "/") else {
            throw Persona99WorkerLaunchError.workerOutsideApplicationBundle
        }
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              (info.st_mode & mode_t(S_IXUSR)) != 0 else {
            throw Persona99WorkerLaunchError.invalidWorkerExecutable
        }
        var spawnError: Int32 = 0
        var exitStatus: Int32 = -1
        var responsePointer: UnsafeMutablePointer<UInt8>?
        var responseLength = 0
        let result = path.withCString { workerPath in
            requestFrame.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return Int32(EINVAL) }
                return FKRunPersona99Worker(workerPath, base, requestFrame.count,
                                            &spawnError, &exitStatus, &responsePointer, &responseLength)
            }
        }
        defer { if let responsePointer { FKFreeBridgeBuffer(responsePointer) } }
        guard result == 0 else { throw Persona99WorkerLaunchError.spawnFailed(spawnError == 0 ? result : spawnError) }
        let response = responsePointer.map { Data(bytes: $0, count: responseLength) }
        return Persona99WorkerLaunchResult(spawnError: 0, childExitStatus: exitStatus, responseFrame: response)
        #else
        throw Persona99WorkerLaunchError.unavailable
        #endif
    }
}
