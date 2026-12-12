# FilterKit 0.0.27 — FK2-02 Authorized Input Staging

## Scope
Implement a single authorized input staging boundary based on the 0.0.26 source baseline.

## Changes
- Add `AuthorizedInputStager` for DEB, ZIP, Dylib and Plist inputs.
- Acquire/release security-scoped access around the complete staging operation on Darwin.
- Coordinate provider-file reads with `NSFileCoordinator` on Darwin.
- Reject non-regular files and symbolic-link inputs.
- Stage a Dylib/Plist sibling pair into one private workspace so inspection uses one consistent snapshot.
- Reuse files already inside FilterKit-owned temporary workspaces to avoid redundant copies.
- Route `PluginInstallationService` inspection and DPKG installation through the staged snapshot.
- Add an internal DPKG path that reuses the authorized immutable DEB snapshot, avoiding the previous second staging copy before privileged execution.
- Track and clean both the authorized-input workspace and ZIP extraction workspace.
- Keep the original selected URL for user-facing diagnostics and preserve the existing `persona99 + cp` Native deployment path.

## Tests
Added tests for paired staging, FilterKit temporary-workspace reuse and symbolic-link rejection.

Executed in the Linux Swift 6.2.1 package environment:
- `swift test`
- 56 tests passed, 0 failures.

## Limitations
This does not constitute an Xcode/iOS device build or a jailbreak-device installation test. Darwin `NSFileCoordinator` and security-scoped URL behavior still require validation in the macOS/Xcode toolchain and on-device file-provider workflows.

## Preserved boundaries
- No changes to `generatedFilter()`.
- No changes to DPKG ownership or uninstall semantics.
- No changes to RootHide conversion policy.
- No replacement of the Native `persona99 + cp` deployment mechanism.
