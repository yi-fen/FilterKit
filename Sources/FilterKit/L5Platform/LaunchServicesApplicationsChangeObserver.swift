import Foundation
import Dispatch

#if canImport(notify)
import notify
#endif

/// Coalesces LaunchServices install/uninstall notifications before requesting one refresh.
public final class LaunchServicesApplicationsChangeObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filterkit.launchservices-observer", qos: .utility)
    private var pending: DispatchWorkItem?
    private var notifyToken: Int32 = 0
    private let onChange: @Sendable () -> Void

    public init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        #if canImport(notify)
        let status = notify_register_dispatch(
            "com.apple.LaunchServices.ApplicationsChanged",
            &notifyToken,
            queue
        ) { [weak self] _ in
            self?.scheduleChange()
        }
        if status != NOTIFY_STATUS_OK { notifyToken = 0 }
        #endif
    }

    private func scheduleChange() {
        pending?.cancel()
        let work = DispatchWorkItem { [onChange] in onChange() }
        pending = work
        queue.asyncAfter(deadline: .now() + .milliseconds(500), execute: work)
    }

    deinit {
        pending?.cancel()
        #if canImport(notify)
        if notifyToken != 0 { notify_cancel(notifyToken) }
        #endif
    }
}
