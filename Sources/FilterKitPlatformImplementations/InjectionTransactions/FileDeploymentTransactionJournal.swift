import Foundation
import FilterKitPlatformAbstraction
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Small atomic JSON journal. The parent directory must be app-private and pre-created by the caller.
public actor FileDeploymentTransactionJournal: DeploymentTransactionJournal {
    private let fileURL: URL
    private var cached: [UUID: DeploymentTransactionRecord]?

    public init(fileURL: URL) { self.fileURL = fileURL }

    public func upsert(_ record: DeploymentTransactionRecord) throws {
        var records = try loadIfNeeded()
        records[record.id] = record
        try persist(records)
        cached = records
    }

    public func record(id: UUID) throws -> DeploymentTransactionRecord? {
        try loadIfNeeded()[id]
    }

    public func unfinishedRecords() throws -> [DeploymentTransactionRecord] {
        try loadIfNeeded().values
            .filter { $0.state != .committed && $0.state != .rolledBack }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private func loadIfNeeded() throws -> [UUID: DeploymentTransactionRecord] {
        if let cached { return cached }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cached = [:]
            return [:]
        }
        // Never follow a journal symlink: otherwise an attacker able to replace the path
        // could make FilterKit parse an unrelated file outside its private data directory.
        let descriptor = fileURL.path.withCString { open($0, O_RDONLY | O_NOFOLLOW) }
        guard descriptor >= 0 else { throw JournalError.readFailed }
        defer { _ = close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_size >= 0, metadata.st_size <= Int64(JournalError.maximumSize) else {
            throw JournalError.invalidJournalFile
        }
        var data = Data()
        data.reserveCapacity(Int(metadata.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in read(descriptor, raw.baseAddress, raw.count) }
            if count == 0 { break }
            guard count > 0, data.count <= JournalError.maximumSize - count else {
                throw JournalError.invalidJournalFile
            }
            data.append(contentsOf: buffer[0..<count])
        }
        let decoded = try JSONDecoder().decode([DeploymentTransactionRecord].self, from: data)
        var result: [UUID: DeploymentTransactionRecord] = [:]
        for record in decoded { result[record.id] = record }
        cached = result
        return result
    }

    private func persist(_ records: [UUID: DeploymentTransactionRecord]) throws {
        let parent = fileURL.deletingLastPathComponent()
        var parentInfo = stat()
        guard parent.path.withCString({ lstat($0, &parentInfo) }) == 0,
              (parentInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw JournalError.parentDirectoryUnavailable
        }
        let ordered = records.values.sorted { $0.createdAt < $1.createdAt }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(ordered)
        let temporary = parent.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).partial")
        let descriptor = temporary.path.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600)) }
        guard descriptor >= 0 else { throw JournalError.writeFailed }
        var shouldRemove = true
        defer {
            _ = close(descriptor)
            if shouldRemove { _ = temporary.path.withCString { unlink($0) } }
        }
        var offset = 0
        let bytes = [UInt8](data)
        while offset < bytes.count {
            let amount = bytes.withUnsafeBytes { raw in
                write(descriptor, raw.baseAddress!.advanced(by: offset), bytes.count - offset)
            }
            guard amount > 0 else { throw JournalError.writeFailed }
            offset += amount
        }
        guard fsync(descriptor) == 0 else { throw JournalError.writeFailed }
        // rename replaces only the journal file itself; the containing directory is app-private.
        let renamed = temporary.path.withCString { src in fileURL.path.withCString { dst in rename(src, dst) } }
        guard renamed == 0 else { throw JournalError.publishFailed }
        shouldRemove = false
        let directoryFD = parent.path.withCString { open($0, O_RDONLY) }
        if directoryFD >= 0 { _ = fsync(directoryFD); _ = close(directoryFD) }
    }

    private enum JournalError: Error {
        static let maximumSize = 4 * 1024 * 1024
        case parentDirectoryUnavailable, readFailed, invalidJournalFile, writeFailed, publishFailed
    }
}
