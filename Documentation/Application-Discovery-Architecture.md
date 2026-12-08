# Application Discovery Architecture

## Flow

`ApplicationsView -> FilterKitStore -> ApplicationService -> ApplicationCache -> ApplicationDiscoveryProviding -> LaunchServicesApplicationProvider`

Icons follow the parallel path:

`ApplicationIconTile -> FilterKitStore -> ApplicationIconService -> ApplicationIconProviding -> AppleApplicationIconProvider -> Objective-C exception-safe UIKit bridge`

## Cache policy

- TTL: 60 seconds.
- Explicit refresh bypasses TTL.
- Concurrent refreshes share one task.
- A failed refresh preserves the last successful snapshot.
- LaunchServices change notifications are debounced before stale marking and refresh.
- Factory prewarms inventory outside the first list render path.

## Discovery rules

- `applicationIdentifier` and `bundleURL` are the authoritative proxy fields.
- Optional metadata fields use proxy values first and a single Info.plist read only for missing values.
- Missing classification evidence produces `unknown`; unknown apps remain visible by default.
- No broad filesystem crawl or guessed jailbreak-specific application directory is used.

## Private API boundary

LaunchServices workspace enumeration and UIKit icon lookup are private Apple interfaces. They are isolated in L6. The Objective-C icon bridge catches NSException. Availability is not assumed from a version number and must be verified on each supported device/runtime.
