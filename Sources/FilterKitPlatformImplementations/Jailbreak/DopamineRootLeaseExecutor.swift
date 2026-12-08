import Foundation
import FilterKitPlatformAbstraction

/// Serializes a short synchronous operation inside a Dopamine root lease.
/// Async work is deliberately forbidden while the caller holds elevated credentials.
public struct DopamineRootLeaseExecutor: PrivilegedExecutionProviding {
    private let bridge: any DopamineRootLeaseBridge
    private let gate = AsyncExecutionGate()

    public init(bridge: any DopamineRootLeaseBridge) { self.bridge = bridge }

    public func capability() async -> PrivilegeCapability {
        PrivilegeReadinessEvaluator.evaluate(.dopamineRootLease, evidence: PrivilegeProbeEvidence())
    }

    public func perform<T: Sendable>(_ operation: @Sendable () throws -> T) async throws -> T {
        guard await gate.acquire() else { throw RootLeaseExecutionError.executorPoisoned }
        do {
            try await bridge.acquireRootLease()
        } catch {
            await gate.release()
            throw error
        }

        let operationResult = Result { try operation() }
        do {
            try await bridge.releaseRootLease()
        } catch {
            await gate.poison()
            if case .failure(let operationError) = operationResult {
                throw RootLeaseExecutionError.operationAndReleaseFailed(
                    operation: String(describing: operationError), release: String(describing: error))
            }
            throw RootLeaseExecutionError.releaseFailed(String(describing: error))
        }
        await gate.release()
        return try operationResult.get()
    }
}

private actor AsyncExecutionGate {
    private var isHeld = false
    private var isPoisoned = false
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    func acquire() async -> Bool {
        if isPoisoned { return false }
        if !isHeld { isHeld = true; return true }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        guard !isPoisoned else { return }
        if waiters.isEmpty { isHeld = false }
        else { waiters.removeFirst().resume(returning: true) }
    }

    func poison() {
        isPoisoned = true
        isHeld = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: false) }
    }
}

public enum RootLeaseExecutionError: Error, Sendable {
    case releaseFailed(String)
    case operationAndReleaseFailed(operation: String, release: String)
    case executorPoisoned
}
