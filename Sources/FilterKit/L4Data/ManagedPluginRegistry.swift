import Foundation

/// Unified durable installation-record center. The legacy native pair registry is
/// retained for compatibility; receipts are stored separately so old installations
/// remain readable and a failed receipt write never rewrites legacy ownership data.
public struct ManagedPluginRegistry: Sendable {
    private struct Entry: Codable, Sendable {
        var identifier: String
        var dylibPath: String
        var plistPath: String
    }

    private let fileURL: URL
    private let recordsURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base.appendingPathComponent("FilterKit/managed-plugins.json")
        }
        self.recordsURL = self.fileURL.deletingLastPathComponent().appendingPathComponent("installation-records.json")
    }

    public func register(identifier: String, dylibPath: String, plistPath: String) throws {
        var entries = load()
        entries.removeAll { $0.identifier == identifier }
        entries.append(Entry(identifier: identifier, dylibPath: dylibPath, plistPath: plistPath))
        try save(entries)
    }

    public func contains(identifier: String, dylibPath: String, plistPath: String) -> Bool {
        load().contains {
            $0.identifier == identifier && $0.dylibPath == dylibPath && $0.plistPath == plistPath
        }
    }

    /// The durable receipt is authoritative; the legacy pair registry is only a
    /// compatibility mirror and may be absent after an interrupted mirror write.
    public func containsNativeInstallation(identifier: String, dylibPath: String, plistPath: String) -> Bool {
        guard let record = installationRecord(identifier: identifier),
              record.ownership == .filterKit, record.backend == .native,
              record.recordState == .complete else { return false }
        return Set(record.installedPaths) == Set([dylibPath, plistPath])
    }

    public func registerInstallation(_ record: PluginInstallationRecord) throws {
        var records = loadInstallationRecords()
        // A package may contain several plugins. Keep one record per plugin identity;
        // package identifier is retained on every component record for package-level removal.
        records.removeAll { $0.identifier == record.identifier }
        records.append(record)
        try saveInstallationRecords(records)
    }

    public func installationRecord(identifier: String) -> PluginInstallationRecord? {
        loadInstallationRecords().first { $0.identifier == identifier }
    }

    public func installationRecords(packageIdentifier: String) -> [PluginInstallationRecord] {
        loadInstallationRecords().filter { $0.packageIdentifier == packageIdentifier }
    }

    public func allInstallationRecords() -> [PluginInstallationRecord] {
        loadInstallationRecords()
    }

    /// Replaces all component receipts for one Debian package atomically.
    public func registerInstallations(_ newRecords: [PluginInstallationRecord], packageIdentifier: String) throws {
        var records = loadInstallationRecords()
        records.removeAll { $0.packageIdentifier == packageIdentifier }
        records.append(contentsOf: newRecords)
        try saveInstallationRecords(records)
    }

    public func removeInstallationRecord(identifier: String) throws {
        var records = loadInstallationRecords()
        records.removeAll { $0.identifier == identifier }
        try saveInstallationRecords(records)
    }

    public func removeInstallationRecords(packageIdentifier: String) throws {
        var records = loadInstallationRecords()
        records.removeAll { $0.packageIdentifier == packageIdentifier }
        try saveInstallationRecords(records)
    }

    public func removeNativeEntry(identifier: String) throws {
        var entries = load()
        entries.removeAll { $0.identifier == identifier }
        try save(entries)
    }

    private func load() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    private func save(_ entries: [Entry]) throws {
        try write(JSONEncoder().encode(entries), to: fileURL)
    }

    private func loadInstallationRecords() -> [PluginInstallationRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let records = try? JSONDecoder().decode([PluginInstallationRecord].self, from: data) else { return [] }
        return records
    }

    private func saveInstallationRecords(_ records: [PluginInstallationRecord]) throws {
        try write(JSONEncoder().encode(records), to: recordsURL)
    }

    private func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
