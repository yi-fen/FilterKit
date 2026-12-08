import Foundation
import FilterKitPlatformAbstraction

/// Bounded LRU cache for encoded icon data. Removed applications are reconciled after each inventory refresh.
public actor ApplicationIconService {
    private let provider: any ApplicationIconProviding
    private var cache: [String: Data] = [:]
    private var recency: [String] = []
    private var allowedBundleIdentifiers: Set<String>?
    private let capacity: Int

    public init(provider: any ApplicationIconProviding, capacity: Int = 256) {
        self.provider = provider
        self.capacity = max(1, capacity)
    }

    public func iconData(bundleIdentifier: String, scale: Double) async -> Data? {
        if let allowedBundleIdentifiers, !allowedBundleIdentifiers.contains(bundleIdentifier) { return nil }
        let key = "\(bundleIdentifier)|\(Int((scale * 1_000).rounded()))"
        if let value = cache[key] { touch(key); return value }
        guard let value = await provider.iconData(bundleIdentifier: bundleIdentifier, scale: scale), !value.isEmpty else { return nil }
        // An app may have been removed while the provider was suspended.
        if let allowedBundleIdentifiers, !allowedBundleIdentifiers.contains(bundleIdentifier) { return nil }
        cache[key] = value
        touch(key)
        while cache.count > capacity, let oldest = recency.first {
            recency.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        return value
    }

    public func reconcile(availableBundleIdentifiers: Set<String>) {
        allowedBundleIdentifiers = availableBundleIdentifiers
        cache = cache.filter { key, _ in
            guard let separator = key.lastIndex(of: "|") else { return false }
            return availableBundleIdentifiers.contains(String(key[..<separator]))
        }
        recency.removeAll { cache[$0] == nil }
    }

    public func invalidate(bundleIdentifier: String? = nil) {
        guard let bundleIdentifier else { cache.removeAll(); recency.removeAll(); return }
        cache = cache.filter { !$0.key.hasPrefix(bundleIdentifier + "|") }
        recency.removeAll { $0.hasPrefix(bundleIdentifier + "|") }
    }

    private func touch(_ key: String) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }
}
