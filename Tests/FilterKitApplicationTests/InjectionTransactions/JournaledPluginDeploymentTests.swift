import XCTest
import FilterKitPlatformAbstraction
import FilterKitPlatformImplementations

final class JournaledPluginDeploymentTests: XCTestCase {
    func testJournalPersistsAndReturnsOnlyUnfinishedTransactions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let journalURL = root.appendingPathComponent("transactions.json")
        let journal = FileDeploymentTransactionJournal(fileURL: journalURL)
        var record = makeRecord()
        try await journal.upsert(record)
        let firstRead = try await journal.record(id: record.id)
        let firstUnfinished = try await journal.unfinishedRecords()
        XCTAssertEqual(firstRead, record)
        XCTAssertEqual(firstUnfinished.count, 1)

        record.state = .committed
        record.updatedAt = Date()
        try await journal.upsert(record)
        let reopened = FileDeploymentTransactionJournal(fileURL: journalURL)
        let reopenedRecord = try await reopened.record(id: record.id)
        let reopenedUnfinished = try await reopened.unfinishedRecords()
        XCTAssertEqual(reopenedRecord?.state, .committed)
        XCTAssertTrue(reopenedUnfinished.isEmpty)
    }

    func testJournalRejectsSymlinkInsteadOfFollowingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let external = root.appendingPathComponent("external.json")
        try Data("[]".utf8).write(to: external)
        let journalURL = root.appendingPathComponent("transactions.json")
        try FileManager.default.createSymbolicLink(at: journalURL, withDestinationURL: external)
        let journal = FileDeploymentTransactionJournal(fileURL: journalURL)
        do {
            _ = try await journal.unfinishedRecords()
            XCTFail("A symlink journal must be rejected")
        } catch { }
    }

    func testJournalRejectsNonDirectoryParentSymlink() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let realDirectory = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: realDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let linkedDirectory = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: realDirectory)
        let journal = FileDeploymentTransactionJournal(fileURL: linkedDirectory.appendingPathComponent("transactions.json"))
        do {
            try await journal.upsert(DeploymentTransactionRecord(pluginIdentifier: "P", targetBundleIdentifier: "com.example.app",
                sourceDylibPath: "/tmp/P.dylib", destinationDylibPath: "/jb/P.dylib", destinationPlistPath: "/jb/P.plist"))
            XCTFail("A symlink parent directory must be rejected")
        } catch { }
    }

    func testDeploymentCommitsOnlyAfterBackendVerification() async throws {
        let journal = InMemoryDeploymentJournal()
        let backend = TestDeploymentBackend()
        let deployment = JournaledPluginDeployment(backend: backend, journal: journal)
        let receipt = try await deployment.deploy(dylib: URL(fileURLWithPath: "/tmp/Test.dylib"),
            filterData: Data("plist".utf8), targetBundleIdentifier: "com.example.app")
        XCTAssertTrue(receipt.contains("committed"))
        let unfinished = await journal.unfinishedRecords()
        let events = await backend.events()
        let records = await journal.allRecords()
        XCTAssertEqual(unfinished.count, 0)
        XCTAssertEqual(events, ["prepare", "commit", "verify"])
        XCTAssertEqual(records.first?.state, .committed)
    }

    func testCommitFailureRollsBackAndRecordsTerminalState() async throws {
        let journal = InMemoryDeploymentJournal()
        let backend = TestDeploymentBackend(failCommit: true)
        let deployment = JournaledPluginDeployment(backend: backend, journal: journal)
        do {
            _ = try await deployment.deploy(dylib: URL(fileURLWithPath: "/tmp/Test.dylib"),
                filterData: Data("plist".utf8), targetBundleIdentifier: "com.example.app")
            XCTFail("Expected deployment failure")
        } catch { }
        let events = await backend.events()
        let records = await journal.allRecords()
        XCTAssertEqual(events, ["prepare", "commit", "rollback"])
        XCTAssertEqual(records.first?.state, .rolledBack)
    }

    func testStartupRecoveryRollsBackUnfinishedTransactions() async throws {
        let journal = InMemoryDeploymentJournal()
        let backend = TestDeploymentBackend()
        let deployment = JournaledPluginDeployment(backend: backend, journal: journal)
        await journal.upsert(makeRecord(state: .committing))
        let result = await deployment.recoverUnfinishedTransactions()
        XCTAssertEqual(result.count, 1)
        let records = await journal.allRecords()
        let events = await backend.events()
        XCTAssertEqual(records.first?.state, .rolledBack)
        XCTAssertEqual(events, ["rollback"])
    }

    private func makeRecord(state: DeploymentTransactionState = .planned) -> DeploymentTransactionRecord {
        DeploymentTransactionRecord(pluginIdentifier: "Test", targetBundleIdentifier: "com.example.app",
            sourceDylibPath: "/tmp/Test.dylib", destinationDylibPath: "/jb/Library/Tweaks/Test.dylib",
            destinationPlistPath: "/jb/Library/Tweaks/Test.plist", state: state)
    }
}

private actor InMemoryDeploymentJournal: DeploymentTransactionJournal {
    private var records: [UUID: DeploymentTransactionRecord] = [:]
    func upsert(_ record: DeploymentTransactionRecord) { records[record.id] = record }
    func record(id: UUID) -> DeploymentTransactionRecord? { records[id] }
    func unfinishedRecords() -> [DeploymentTransactionRecord] {
        records.values.filter { $0.state != .committed && $0.state != .rolledBack }
    }
    func allRecords() -> [DeploymentTransactionRecord] { Array(records.values) }
}

private actor TestDeploymentBackend: PluginPairDeploymentBackend {
    private var log: [String] = []
    private let failCommit: Bool
    init(failCommit: Bool = false) { self.failCommit = failCommit }
    func makeRecord(dylib: URL, filterData: Data, targetBundleIdentifier: String) -> DeploymentTransactionRecord {
        DeploymentTransactionRecord(pluginIdentifier: "Test", targetBundleIdentifier: targetBundleIdentifier,
            sourceDylibPath: dylib.path, destinationDylibPath: "/jb/Library/Tweaks/Test.dylib",
            destinationPlistPath: "/jb/Library/Tweaks/Test.plist")
    }
    func prepare(record: DeploymentTransactionRecord, filterData: Data) { log.append("prepare") }
    func commit(record: DeploymentTransactionRecord) throws {
        log.append("commit")
        if failCommit { throw TestError.expected }
    }
    func verify(record: DeploymentTransactionRecord) { log.append("verify") }
    func rollback(record: DeploymentTransactionRecord) { log.append("rollback") }
    func events() -> [String] { log }
    enum TestError: Error { case expected }
}
