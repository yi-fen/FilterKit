# Applications 注入流程 0.0.6（修订）

```text
Applications -> App Detail -> File Importer
  -> DEB   -> APT/DPKG route only
  -> dylib -> Mach-O validation -> same-basename sibling plist or generated same-basename plist
  -> plist -> locate same-basename dylib -> preserve valid vendor Filter dictionary
  -> ZIP   -> one dylib + optional same-basename plist -> secure extraction -> same manual-injection route
  -> ManualInjectionPlan -> authenticated FilterKit Helper contract
  -> Helper verifies peer, path capability, package ownership and manifest ownership
  -> journaled pair deployment -> verified receipt
```

ZIP is not a generic archive import. It contains only one dylib and optionally its matching plist. If the plist is absent, FilterKit generates a same-basename plist scoped to the selected app Bundle ID. Existing valid plist semantics are preserved and not rewritten to force the current target into vendor rules.

DEB is not unpacked or copied by FilterKit. It is always handed to APT/DPKG.

Privilege sources are separate capabilities:
- Dopamine `jbclient_dopamine_get_root/drop_root`: scoped root lease for the current process.
- Sileo RootHide persona 99: root-persona child process spawn.
- FilterKit Helper: trusted, narrow transaction endpoint. It is not interchangeable with either root-acquisition mechanism.

Current build status: ZIP parser and import planning are implemented and tested. The default composition root still uses an unavailable deployment backend. A real Helper launchd registration, authenticated IPC transport/server, DPKG ownership query, journaled deployment and target-device validation remain outstanding. No UI state may claim deployed or loaded until the helper receipt exists; runtime-loaded evidence is a separate state.
