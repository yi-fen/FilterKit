# FilterKit 3.0 — 0.0.5

FilterKit 3.0 is being rebuilt on a six-layer architecture. This build adds read-only discovery of installed iOS applications and installed plugin packages for Rootless / RootHide environments.

## Current version

- Marketing version: `3.0`
- Build: `0.0.5`
- Revision: `0.0.5-fix2`

## Product pages

1. Applications
2. Plugins
3. Sources
4. Settings

The only runtime control layers remain:

- one global run switch per plugin (Plugins page);
- one independent switch per APP × plugin relation (Application detail).

No APP-wide injection switch and no third switch layer are introduced.

## 0.0.5 work

- The Applications and Plugins pages trigger one shared automatic inventory scan on first entry per app launch; manual refresh remains available.
- App icons appear in the Applications list and next to related target apps on the Plugins page. Lookup uses the runtime-checked SpringBoard icon selector from the historical TrollFools-oriented provider, then falls back to bundle icon resources.
- Application-detail switches are labelled as APP × plugin controls; the misleading global-switch wording and explanatory sentence were removed from the Application information section.
- Plugin-global and APP × plugin switches now update the on-disk Filter Plist configuration. Changes apply to newly launched processes; an already-running app is not force-ejected.
- Unsupported Filter Plist shapes fail closed instead of changing only the UI state.

## F0 inventory work

- RootHide `jbroot()` / libroot jbroot-prefix runtime bridge.
- Evidence-based Rootless / RootHide detection, including Dopamine RootHide 2.x/3.x and relocated Rootless v2 markers.
- Shallow APP bundle discovery from known application roots.
- APP metadata from `Info.plist` and localized `InfoPlist.strings`.
- DPKG status and installed file-manifest parsing.
- Whole-DEB package grouping; dylibs, filter Plists, frameworks, bundles and resources are package components.
- Injection-directory dylib/Plist pairing, including dylibs with no Plist.
- Historical plugin switches and APP×plugin controls are preserved across package removal/reinstallation.
- System apps are hidden by default in the Applications UI.

## Build and tests

```sh
swift test
```

The core test suite is portable and runs on Linux. The iOS app still requires a macOS/Xcode + iOS SDK build and Rootless/RootHide device verification. The entitlement files in `Config/` are references and are not automatically applied to every build.

## Documentation

See `Documentation/0.0.4-F0-真实APP与插件库存发现.md` for the source audit, official API references, inventory rules, safety boundaries, and test results.


## GitHub DEB build (F1)

Use Actions → **FilterKit 0.0.5-fix2 DEB Build** → Run workflow. Select `rootless`, `roothide`, or `both`; each target is built with its matching Theos distribution and uploaded as a separate artifact. See `Documentation/0.0.4-F1-GitHub在线DEB构建.md`.

See `Documentation/0.0.5-自动库存扫描-APP图标-双开关真实执行.md` for implementation details and device-verification limits.


## 0.0.5-fix2 permission and switch correction

- The Application detail switch is explicitly APP × plugin scoped; the plugin-global status row is removed from the Application detail UI.
- APP-level control only changes the current APP Bundle ID in the effective `Filter.Bundles`; it does not move the Plist or change the Plugins-page global switch.
- Plugin-global control still moves/restores the whole plugin Filter Plist.
- Protected injection-directory writes use a verified persona-99 root child process, require actual uid/gid 0, preserve file ownership/mode, and fail closed if root execution is unavailable.
- Rootless and RootHide entitlements now include `com.apple.private.persona-mgmt`; the signing script verifies it.
- Debian package version is `0.0.5+fix2` so it upgrades the previous `0.0.5` package.

See `Documentation/0.0.5-fix2-应用级开关与受保护Plist权限修复.md`. Real-device Rootless/RootHide privilege and injection behavior still require device verification.
