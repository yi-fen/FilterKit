import Foundation

public struct Persona99WorkerLaunchResult: Sendable, Equatable {
    public let spawnError: Int32
    public let childExitStatus: Int32
    public let responseFrame: Data?

    public init(spawnError: Int32, childExitStatus: Int32, responseFrame: Data?) {
        self.spawnError = spawnError
        self.childExitStatus = childExitStatus
        self.responseFrame = responseFrame
    }

    public var wasSpawned: Bool { spawnError == 0 && childExitStatus >= 0 }
}

/// Narrow process launcher contract. It does not itself authorize deployment; callers must decode
/// the worker response and independently verify the worker identity and request correlation.
public protocol Persona99WorkerProcessLaunching: Sendable {
    func launch(workerURL: URL, requestFrame: Data) async throws -> Persona99WorkerLaunchResult
}

public enum Persona99WorkerLaunchError: Error, Sendable, Equatable {
    case unavailable
    case workerOutsideApplicationBundle
    case invalidWorkerExecutable
    case frameTooLarge
    case spawnFailed(Int32)
}
