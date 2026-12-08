#if canImport(UIKit) && canImport(FilterKitApplePrivateBridge)
import UIKit
import FilterKitApplePrivateBridge

enum FKApplicationIconBridge {
    static func lookup(bundleIdentifier: String, scale: CGFloat) -> UIImage? {
        var image: UIImage?
        let status = FKLookupApplicationIcon(bundleIdentifier, scale, &image)
        guard status == .success else { return nil }
        return image
    }
}
#endif
