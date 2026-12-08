# FilterKit 0.0.22

FilterKit 0.0.22 advances the formal Persona 99 worker trust path. It binds the AF_UNIX `LOCAL_PEERPID` credential to the running parent executable's kernel CDHash, extracts the matching CodeDirectory Signing Identifier and Team Identifier, reads the live entitlement blob through `csops`, and rejects PID reuse or signature changes during inspection.

The build now signs the parent app with the two required Persona 99 entitlements and signs the one-shot worker with a separate identifier and an empty entitlement set. A concrete on-demand worker client performs correlated protocol-v3 handshakes and can be injected into the existing `WorkerBackedPluginPairDeploymentBackend`. No resident RootDaemon is created.

Important boundary: the worker authenticates the parent but still rejects actual pair operations with `worker_operation_backend_not_connected`. `FilterKitFactory` continues to use `UnavailableInjectionDeployment`; no real plugin deployment or ElleKit load is claimed. The Darwin Objective-C bridge has not yet been compiled with Xcode/iOS SDK or verified on a Dopamine device.

See `Documentation/0.0.22-正式开发报告.md` for the exact implementation, test results, and remaining device-validation work.


The macOS packaging workflow now performs strict post-signing and post-staging verification of both arm64 Mach-O executables and their final entitlement sets. Verification errors are fatal; the workflow no longer suppresses `ldid -e` failures.
