import Foundation
import FilterKitPlatformAbstraction

/// Coordinates one dylib + plist deployment as a recoverable transaction.
/// The privileged backend is deliberately injected; no app-process filesystem fallback exists.
public struct JournaledPluginDeployment: InjectionDeploymentProviding {
    private let backend: any PluginPairDeploymentBackend
    private let journal: any DeploymentTransactionJournal

    public init(backend: any PluginPairDeploymentBackend, journal: any DeploymentTransactionJournal) {
        self.backend = backend
        self.journal = journal
    }

    public func deploy(dylib: URL, filterData: Data, targetBundleIdentifier: String) async throws -> String {
        let record = try await backend.makeRecord(dylib: dylib, filterData: filterData, targetBundleIdentifier: targetBundleIdentifier)
        guard !record.pluginIdentifier.isEmpty,
              !record.targetBundleIdentifier.isEmpty,
              record.targetBundleIdentifier == targetBundleIdentifier,
              !record.destinationDylibPath.isEmpty,
              !record.destinationPlistPath.isEmpty else {
            throw DeploymentTransactionError.invalidPlan
        }

        try await journal.upsert(record)
        do {
            try await backend.prepare(record: record, filterData: filterData)
            var prepared = record
            prepared.state = .prepared
            prepared.updatedAt = Date()
            try await journal.upsert(prepared)

            var committing = prepared
            committing.state = .committing
            committing.updatedAt = Date()
            try await journal.upsert(committing)

            try await backend.commit(record: committing)
            try await backend.verify(record: committing)

            var committed = committing
            committed.state = .committed
            committed.updatedAt = Date()
            committed.detail = "Dylib and plist pair verified."
            try await journal.upsert(committed)
            await backend.finalize(record: committed)
            return "Transaction \(record.id.uuidString) committed."
        } catch let deploymentError {
            var rollingBack = record
            rollingBack.state = .rollingBack
            rollingBack.updatedAt = Date()
            rollingBack.detail = String(describing: deploymentError)
            // A journal write failure must not prevent the actual rollback attempt.
            let transitionWriteError: String?
            do {
                try await journal.upsert(rollingBack)
                transitionWriteError = nil
            } catch {
                transitionWriteError = String(describing: error)
            }
            do {
                try await backend.rollback(record: rollingBack)
            } catch {
                rollingBack.state = .recoveryRequired
                rollingBack.updatedAt = Date()
                rollingBack.detail = "Rollback requires recovery: \(error)"
                try? await journal.upsert(rollingBack)
                throw DeploymentTransactionError.rollbackFailed(String(describing: error))
            }
            rollingBack.state = .rolledBack
            rollingBack.updatedAt = Date()
            rollingBack.detail = transitionWriteError.map {
                "Deployment failed and was rolled back; Journal transition warning: \($0)"
            } ?? "Deployment failed; transaction rolled back."
            do {
                try await journal.upsert(rollingBack)
            } catch {
                var recovery = rollingBack
                recovery.state = .recoveryRequired
                recovery.updatedAt = Date()
                recovery.detail = "Rollback completed, but terminal Journal state could not be persisted: \(error)"
                try? await journal.upsert(recovery)
                throw DeploymentTransactionError.rollbackFailed(String(describing: error))
            }
            await backend.finalize(record: rollingBack)
            throw DeploymentTransactionError.commitFailed(String(describing: deploymentError))
        }
    }

    /// Run at startup only after the privileged backend has authenticated and is available.
    /// Every unfinished transaction is rolled back idempotently; uncertain states remain visible.
    public func recoverUnfinishedTransactions() async -> [UUID: String] {
        var outcomes: [UUID: String] = [:]
        let records: [DeploymentTransactionRecord]
        do { records = try await journal.unfinishedRecords() }
        catch { return [:] }

        for var record in records {
            do {
                try await backend.rollback(record: record)
                record.state = .rolledBack
                record.updatedAt = Date()
                record.detail = "Recovered by startup rollback."
                try await journal.upsert(record)
                await backend.finalize(record: record)
                outcomes[record.id] = "rolledBack"
            } catch {
                record.state = .recoveryRequired
                record.updatedAt = Date()
                record.detail = "Startup recovery failed: \(error)"
                try? await journal.upsert(record)
                outcomes[record.id] = "recoveryRequired"
            }
        }
        return outcomes
    }
}
