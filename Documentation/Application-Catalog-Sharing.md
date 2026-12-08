# Application Catalog Sharing Contract

`ApplicationCatalogProviding` is the shared read-only contract for features that need to resolve an installed application.

- `applicationSnapshot()` returns the most recent successful inventory; it does not trigger a new scan.
- `application(bundleIdentifier:)` resolves an app from that same inventory.
- `ApplicationService` is the single implementation backed by the single `ApplicationCache`.
- Future PluginService receives this contract by dependency injection. It must not instantiate another LaunchServices provider or maintain another installed-app inventory.
- If no snapshot exists, the caller can request the ApplicationService refresh through the designated application workflow; it must not start an independent scan.

This contract shares application identity and metadata. It does not imply that an app is injectable, writable, trusted, or eligible for a plugin association.
