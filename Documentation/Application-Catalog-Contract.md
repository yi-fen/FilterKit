# Application Catalog Contract

`ApplicationCatalogProviding` is the shared read-only boundary for all features that need to refer to installed applications.

- `applications(forceRefresh:)`: returns the current usable snapshot, refreshing only when forced, stale, or expired.
- `applicationSnapshot()`: returns the last published snapshot without starting I/O; intended for warm rendering.
- `application(bundleIdentifier:)`: resolves one application from the last published snapshot.

Future PluginService should receive this contract through dependency injection. It must not instantiate a second LaunchServices provider or maintain a duplicate installed-application inventory. Dedicated/Extended associations should store Bundle IDs and resolve display metadata through this catalog.
