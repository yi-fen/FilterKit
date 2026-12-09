#if canImport(SwiftUI) && canImport(UIKit)
import Foundation
import Combine
import UIKit

/// One in-memory LaunchServices inventory shared by Applications and Plugins.
/// It is never persisted and every refresh publishes one complete scan result.
@MainActor
final class ApplicationInventoryStore: ObservableObject {
    static let shared = ApplicationInventoryStore()

    @Published private(set) var applications: [ApplicationDescriptor] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh = Date.distantPast
    @Published private(set) var scanMessage = ""

    private let provider = LaunchServicesApplicationProvider()
    private var changeObserver: LaunchServicesApplicationsChangeObserver?

    private init() {
        changeObserver = LaunchServicesApplicationsChangeObserver { [weak self] in
            Task { @MainActor [weak self] in
                ApplicationIconProvider.invalidateAll()
                await self?.refresh(force: true)
            }
        }
    }

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        guard force || Date().timeIntervalSince(lastRefresh) > 45 else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let result = try await provider.discoverApplications()
            guard !result.applications.isEmpty else { return }
            applications = result.applications
            lastRefresh = Date()
            scanMessage = String(
                format: NSLocalizedString("已发现 %d 个应用 · 完整扫描 %d ms", comment: "Application scan summary"),
                result.applications.count, Int(result.durationMilliseconds))
        } catch {
            scanMessage = applications.isEmpty ? error.localizedDescription : "扫描失败，保留当前列表 · \(error.localizedDescription)"
        }
    }
}
#endif
