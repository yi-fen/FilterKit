import XCTest
@testable import FilterKitCore

final class NativeBatchTransactionTests: XCTestCase {
    private struct Receipt: Equatable {
        let id: Int
        let wasAlreadyPresent: Bool
    }

    func testFailureRollsBackOnlyNewReceiptsInReverseOrder() throws {
        var rollbackOrder: [Int] = []
        XCTAssertThrowsError(try NativeBatchTransaction.execute(
            [1, 2, 3],
            deploy: { value -> Receipt in
                if value == 3 { throw TestFailure.expected }
                return Receipt(id: value, wasAlreadyPresent: value == 1)
            },
            isNew: { !$0.wasAlreadyPresent },
            rollback: { rollbackOrder.append($0.id) }
        ))
        XCTAssertEqual(rollbackOrder, [2])
    }

    func testSuccessfulBatchReturnsReceiptsWithoutRollback() throws {
        var rollbackCalled = false
        let receipts = try NativeBatchTransaction.execute(
            [1, 2],
            deploy: { Receipt(id: $0, wasAlreadyPresent: false) },
            isNew: { !$0.wasAlreadyPresent },
            rollback: { _ in rollbackCalled = true }
        )
        XCTAssertEqual(receipts.map(\.id), [1, 2])
        XCTAssertFalse(rollbackCalled)
    }

    func testRollbackFailureIsReportedAlongsidePrimaryFailure() throws {
        XCTAssertThrowsError(try NativeBatchTransaction.execute(
            [1, 2],
            deploy: { value -> Receipt in
                if value == 2 { throw TestFailure.expected }
                return Receipt(id: value, wasAlreadyPresent: false)
            },
            isNew: { !$0.wasAlreadyPresent },
            rollback: { _ in throw TestFailure.rollback }
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("回滚失败"))
        }
    }

    private enum TestFailure: Error {
        case expected
        case rollback
    }
}
