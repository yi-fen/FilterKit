import Foundation

public protocol ApplicationIconProviding: Sendable {
    var providerIdentifier: String { get }
    func iconData(bundleIdentifier: String, scale: Double) async -> Data?
}
