import Foundation

public actor PluginSourceRepository {
    private let store: JSONFileStore<[PluginSource]>
    public init(fileURL: URL) { store = JSONFileStore(fileURL: fileURL) }
    public func all() async throws -> [PluginSource] { try await store.load() ?? [] }
    public func saveAll(_ sources: [PluginSource]) async throws { try await store.save(sources) }
    public func upsert(_ source: PluginSource) async throws {
        var values = try await all()
        if let index = values.firstIndex(where: { $0.id == source.id }) { values[index] = source }
        else { values.append(source) }
        try await saveAll(values)
    }
    public func remove(id: UUID) async throws {
        try await saveAll(try await all().filter { $0.id != id })
    }
}
