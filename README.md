# FilterKit 0.0.23

FilterKit 0.0.23 repairs the Applications inventory refresh lifecycle and the application-detail navigation layout, based on the supplied `FilterKit-0.0.22-CI-Fix12` source.

The shared Store no longer invalidates an earlier caller merely because another startup, foreground, or view refresh overlaps it. It counts active refresh callers and publishes the shared cache result to each caller. Cache waiters also re-check the scan generation after suspension so an invalidated in-flight result cannot escape through the waiter path. Discovery runs at utility priority.

The LaunchServices adapter now rejects an empty proxy response or a response containing no usable application records as a discovery failure. Such a transient/malformed response is not cached as a valid empty inventory, and the last known-good inventory remains available. The Applications page distinguishes an empty inventory from a search with no matches and offers retry/clear-search actions. Application detail uses an inline navigation title to prevent large-title overlap with the first metadata rows.

The existing Worker deployment path remains fail-closed. This release does not claim iOS SDK or device validation; LaunchServices private-selector behavior must still be verified on the target iOS/jailbreak environment.

See `Documentation/0.0.23-正式开发报告.md` for implementation details, tests, and remaining validation boundaries.
