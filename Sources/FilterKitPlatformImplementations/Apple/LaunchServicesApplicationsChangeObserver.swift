import Foundation
import Dispatch

#if canImport(notify)
import notify
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Process-lifetime observer for LaunchServices inventory changes and foreground refresh.
/// Platform callbacks never scan inline; they only schedule work on the shared store.
public final class LaunchServicesApplicationsChangeObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filterkit.application-inventory-observer", qos: .utility)
    private var pending: DispatchWorkItem?
    private var notifyToken: Int32 = 0
    private var foregroundToken: NSObjectProtocol?
    private let onChange: @Sendable () -> Void
    private let onForeground: @Sendable () -> Void

    public init(onChange: @escaping @Sendable () -> Void,
                onForeground: @escaping @Sendable () -> Void = {}) {
        self.onChange = onChange
        self.onForeground = onForeground

        #if canImport(notify)
        let status = notify_register_dispatch("com.apple.LaunchServices.ApplicationsChanged", &notifyToken, queue) { [weak self] _ in
            self?.scheduleChange()
        }
        if status != NOTIFY_STATUS_OK { notifyToken = 0 }
        #endif

        #if canImport(UIKit)
        foregroundToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [onForeground] _ in onForeground() }
        #endif
    }

    private func scheduleChange() {
        // notify_register_dispatch delivers on `queue`, so pending is serialized here.
        pending?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        pending = item
        queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: item)
    }

    deinit {
        pending?.cancel()
        #if canImport(notify)
        if notifyToken != 0 { notify_cancel(notifyToken) }
        #endif
        if let foregroundToken { NotificationCenter.default.removeObserver(foregroundToken) }
    }
}
