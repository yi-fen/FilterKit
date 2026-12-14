# FilterKit 3.0 — 0.0.4-F1

FilterKit 3.0 is being rebuilt on a six-layer architecture. This build adds read-only discovery of installed iOS applications and installed plugin packages for Rootless / RootHide environments.

## Current version

- Marketing version: `3.0`
- Build: `0.0.4`
- Revision: `0.0.4-F1`

## Product pages

1. Applications
2. Plugins
3. Sources
4. Settings

The only runtime control layers remain:

- one global run switch per plugin (Plugins page);
- one independent switch per APP × plugin relation (Application detail).

No APP-wide injection switch and no third switch layer are introduced.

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

Use Actions → **FilterKit 0.0.4-F1 DEB Build** → Run workflow. Select `rootless`, `roothide`, or `both`; each target is built with its matching Theos distribution and uploaded as a separate artifact. See `Documentation/0.0.4-F1-GitHub在线DEB构建.md`.
