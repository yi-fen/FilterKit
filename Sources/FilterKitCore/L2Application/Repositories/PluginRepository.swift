import Foundation

public actor PluginRepository {
    private let store: JSONFileStore<[Plugin]>
    public init(fileURL: URL) { store = JSONFileStore(fileURL: fileURL) }
    public func all() async throws -> [Plugin] { try await store.load() ?? [] }
    public func saveAll(_ plugins: [Plugin]) async throws { try await store.save(plugins) }
    public func upsert(_ plugin: Plugin) async throws {
        var values = try await all()
        if let index = values.firstIndex(where: { $0.id == plugin.id }) { values[index] = plugin }
        else { values.append(plugin) }
        try await saveAll(values)
    }
    public func remove(id: UUID) async throws {
        try await saveAll(try await all().filter { $0.id != id })
    }
}
