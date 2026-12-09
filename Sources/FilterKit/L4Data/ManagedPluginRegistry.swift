import Foundation

/// The sole persistent ownership evidence maintained by FilterKit is a Native
/// deployment receipt. DPKG ownership is never inferred from this file; it is
/// resolved live from dpkg status + info/*.list.
public struct ManagedPluginRegistry: Sendable {
    private let recordsURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.recordsURL = fileURL.deletingLastPathComponent().appendingPathComponent("installation-records.json")
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.recordsURL = base.appendingPathComponent("FilterKit/installation-records.json")
        }
    }

    public func containsNativeInstallation(identifier: String, dylibPath: String, plistPath: String) -> Bool {
        guard let record = installationRecord(identifier: identifier),
              record.backend == .native, record.ownership == .filterKit else { return false }
        return Set(record.installedPaths) == Set([dylibPath, plistPath])
    }

    public func registerInstallation(_ record: PluginInstallationRecord) throws {
        var records = loadInstallationRecords()
        records.removeAll { $0.identifier == record.identifier }
        records.append(record)
        try saveInstallationRecords(records)
    }

    public func installationRecord(identifier: String) -> PluginInstallationRecord? {
        loadInstallationRecords().first { $0.identifier == identifier }
    }

    public func allInstallationRecords() -> [PluginInstallationRecord] {
        loadInstallationRecords()
    }

    public func removeInstallationRecord(identifier: String) throws {
        var records = loadInstallationRecords()
        records.removeAll { $0.identifier == identifier }
        try saveInstallationRecords(records)
    }

    private func loadInstallationRecords() -> [PluginInstallationRecord] {
        guard let data = try? Data(contentsOf: recordsURL),
              let records = try? JSONDecoder().decode([PluginInstallationRecord].self, from: data) else { return [] }
        // Migrate the old mixed receipt file in place: discard cached DPKG receipts
        // and rewrite Native receipts without source/input/completeness/recordState
        // fields. This is a one-time normalization; legacy managed-plugins.json is
        // never read or written.
        let nativeRecords = records.filter { $0.backend == .native && $0.ownership == .filterKit }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let normalized = try? encoder.encode(nativeRecords), normalized != data {
            try? normalized.write(to: recordsURL, options: .atomic)
        }
        return nativeRecords
    }

    private func saveInstallationRecords(_ records: [PluginInstallationRecord]) throws {
        let directory = recordsURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(records).write(to: recordsURL, options: .atomic)
    }
}
