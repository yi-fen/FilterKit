import Foundation

/// Persists the APP-page switch by the compound identity (pluginID, Bundle ID).
/// No APP-wide injection flag is stored. Missing entries default to enabled.
public actor PluginApplicationControlRepository {
    private let store: JSONFileStore<[PluginApplicationControl]>

    public init(fileURL: URL) { store = JSONFileStore(fileURL: fileURL) }

    public func all() async throws -> [PluginApplicationControl] {
        try await store.load() ?? []
    }

    public func saveAll(_ controls: [PluginApplicationControl]) async throws {
        try await store.save(controls)
    }

    public func isEnabled(pluginID: UUID, bundleIdentifier: String) async throws -> Bool {
        let key = PluginApplicationControl.key(pluginID: pluginID, bundleIdentifier: bundleIdentifier)
        return try await all().first(where: { $0.id == key })?.isEnabled ?? true
    }

    public func setEnabled(_ enabled: Bool, pluginID: UUID, bundleIdentifier: String) async throws {
        let bundleID = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { throw PluginRelationControlError.invalidBundleIdentifier }
        var values = try await all()
        let key = PluginApplicationControl.key(pluginID: pluginID, bundleIdentifier: bundleID)
        let matches = values.indices.filter { values[$0].id == key }
        if let first = matches.first {
            values[first].isEnabled = enabled
            // Repair duplicate rows for this key during an ordinary write.
            for index in matches.dropFirst().reversed() { values.remove(at: index) }
        } else {
            values.append(.init(pluginID: pluginID, bundleIdentifier: bundleID, isEnabled: enabled))
        }
        try await store.save(values)
    }

    public func remove(pluginID: UUID, bundleIdentifier: String) async throws {
        let key = PluginApplicationControl.key(pluginID: pluginID, bundleIdentifier: bundleIdentifier)
        try await store.save(try await all().filter { $0.id != key })
    }

    public func removeAll(for pluginID: UUID) async throws {
        try await store.save(try await all().filter { $0.pluginID != pluginID })
    }

    public func removeAll(forBundleIdentifier bundleIdentifier: String) async throws {
        try await store.save(try await all().filter { $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) != .orderedSame })
    }

    /// Keeps only one row per compound key and only keys present in validRelations.
    /// The first persisted row wins; this avoids silently changing a user's saved switch.
    @discardableResult
    public func reconcile(validRelations: Set<String>) async throws -> Int {
        let current = try await all()
        var seen = Set<String>()
        var kept: [PluginApplicationControl] = []
        for item in current {
            guard validRelations.contains(item.id), seen.insert(item.id).inserted else { continue }
            kept.append(item)
        }
        let removed = current.count - kept.count
        if removed > 0 { try await store.save(kept) }
        return removed
    }
}
