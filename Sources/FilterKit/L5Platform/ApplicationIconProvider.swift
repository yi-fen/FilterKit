import Foundation

#if canImport(UIKit) && canImport(ObjectiveC)
import UIKit
import ObjectiveC.runtime

/// Uses the same SpringBoard icon lookup entry point used by TrollFools.
/// Icon work is requested per visible row and never blocks LaunchServices inventory.
public struct ApplicationIconResult: @unchecked Sendable {
    public let image: UIImage?
    public init(image: UIImage?) { self.image = image }
}

private final class ApplicationImageCache: @unchecked Sendable {
    let storage: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 240
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()
}

public enum ApplicationIconProvider {
    private static let cache = ApplicationImageCache()

    /// Drop a specific scale variant after an app update.
    public static func invalidate(bundleIdentifier: String, scale: CGFloat) {
        let key = "\(bundleIdentifier)|\(Int(scale * 100))" as NSString
        cache.storage.removeObject(forKey: key)
        NotificationCenter.default.post(name: .filterKitApplicationIconsDidChange, object: nil)
    }

    /// Clear all cached icons after LaunchServices reports an application change.
    public static func invalidateAll() {
        cache.storage.removeAllObjects()
        NotificationCenter.default.post(name: .filterKitApplicationIconsDidChange, object: nil)
    }

    public static func icon(bundleIdentifier: String, scale: CGFloat) -> UIImage? {
        let key = "\(bundleIdentifier)|\(Int(scale * 100))" as NSString
        if let cached = cache.storage.object(forKey: key) { return cached }

        let selector = NSSelectorFromString("_applicationIconImageForBundleIdentifier:format:scale:")
        guard let method = class_getClassMethod(UIImage.self, selector) else { return nil }
        typealias IconFunction = @convention(c) (AnyClass, Selector, NSString, Int32, CGFloat) -> UIImage?
        let implementation = method_getImplementation(method)
        let function = unsafeBitCast(implementation, to: IconFunction.self)
        guard let image = function(UIImage.self, selector, bundleIdentifier as NSString, 0, scale) else { return nil }
        let pixelCost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        cache.storage.setObject(image, forKey: key, cost: max(pixelCost, 1))
        return image
    }
}
public extension Notification.Name {
    static let filterKitApplicationIconsDidChange = Notification.Name("com.filterkit.application-icons-changed")
}
#else
public struct ApplicationIconResult: @unchecked Sendable {
    public let image: Any?
    public init(image: Any?) { self.image = image }
}
public enum ApplicationIconProvider {
    public static func icon(bundleIdentifier: String, scale: Double) -> Any? { nil }
}
#endif
