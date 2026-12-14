import Foundation

public actor ApplicationRepository {
    private let store: JSONFileStore<[InstalledApplication]>
    public init(fileURL: URL) { store = JSONFileStore(fileURL: fileURL) }
    public func all() async throws -> [InstalledApplication] { try await store.load() ?? [] }
    public func saveAll(_ applications: [InstalledApplication]) async throws { try await store.save(applications) }
    public func upsert(_ application: InstalledApplication) async throws {
        var values = try await all()
        if let index = values.firstIndex(where: { $0.bundleIdentifier.caseInsensitiveCompare(application.bundleIdentifier) == .orderedSame }) {
            values[index] = application
        } else { values.append(application) }
        try await saveAll(values)
    }
    public func remove(bundleIdentifier: String) async throws {
        try await saveAll(try await all().filter { $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) != .orderedSame })
    }
}
