import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

final class DopamineRootLeaseExecutorTests: XCTestCase {
    func testLeaseIsReleasedWhenSynchronousOperationThrows() async {
        let bridge = RecordingDopamineBridge()
        let executor = DopamineRootLeaseExecutor(bridge: bridge)
        do {
            _ = try await executor.perform { () -> Int in throw ExpectedFailure.operation }
            XCTFail("Expected operation failure")
        } catch is ExpectedFailure {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let events = await bridge.eventsSnapshot()
        XCTAssertEqual(events, ["acquire", "release"])
    }

    func testReleaseFailurePoisonsExecutorAndBlocksFutureOperations() async {
        let bridge = RecordingDopamineBridge(failRelease: true)
        let executor = DopamineRootLeaseExecutor(bridge: bridge)
        do {
            _ = try await executor.perform { 1 }
            XCTFail("Expected release failure")
        } catch {
            // Expected; credential state is now unknown, so the executor must stay closed.
        }
        do {
            _ = try await executor.perform { 2 }
            XCTFail("Poisoned executor must reject subsequent work")
        } catch RootLeaseExecutionError.executorPoisoned {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let events = await bridge.eventsSnapshot()
        XCTAssertEqual(events, ["acquire", "release"])
    }

    func testLeaseAcquisitionFailureDoesNotRunOperationOrAttemptRelease() async {
        let bridge = RecordingDopamineBridge(failAcquire: true)
        let executor = DopamineRootLeaseExecutor(bridge: bridge)
        do {
            _ = try await executor.perform { 1 }
            XCTFail("Expected acquire failure")
        } catch {
            // Expected.
        }
        let events = await bridge.eventsSnapshot()
        XCTAssertEqual(events, ["acquire"])
    }

    private enum ExpectedFailure: Error { case operation }
}

private actor RecordingDopamineBridge: DopamineRootLeaseBridge {
    private(set) var events: [String] = []
    private let failAcquire: Bool
    private let failRelease: Bool
    init(failAcquire: Bool = false, failRelease: Bool = false) {
        self.failAcquire = failAcquire
        self.failRelease = failRelease
    }
    func acquireRootLease() async throws {
        events.append("acquire")
        if failAcquire { throw BridgeFailure.acquire }
    }
    func releaseRootLease() async throws {
        events.append("release")
        if failRelease { throw BridgeFailure.release }
    }
    func eventsSnapshot() -> [String] { events }
    private enum BridgeFailure: Error { case acquire, release }
}
