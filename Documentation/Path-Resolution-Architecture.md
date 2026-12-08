# Path Resolution Architecture

## Data flow

`Application Service → PathResolver → JailbreakPathProviding → Platform bridge`

`PathResolver` depends only on the protocol and normalized path result. It does not import Dopamine, RootHide, ElleKit, Sileo, or jailbreak-specific headers.

## Provider roles

| Provider | Upstream capability | Meaning | Status in 0.0.1 |
|---|---|---|---|
| RootHidePathProvider | `rootfs(path)` | rootfs-based path to jbroot-based path | Adapter contract implemented; runtime symbol bridge pending device validation |
| LibJailbreakPathProvider | `get_jbroot()` | Returns the current jailbreak root; FilterKit appends a validated absolute relative path | Adapter contract implemented; runtime symbol bridge pending device validation |
| FilesystemProbePathProvider | Explicit candidate roots | Conservative fallback based on an existing target path | Implemented; candidates must be supplied by platform composition |

## Important distinctions

- `jbroot()` and `rootfs()` are inverse conversions; they are not interchangeable.
- `get_jbroot()` is not assumed to be globally exported or callable from an ordinary app.
- A successful path conversion does not prove the target exists.
- An existing target does not prove it is readable or writable.
- A writable path does not prove the process has the required ownership, entitlement, or privileged identity for a safe deployment transaction.
- `/var/jb` is not embedded in domain logic and is not treated as the canonical RootHide root. RootHide may use a randomized jbroot location; a symlink is only a possible alias.
- Provider failure is local to the capability. It must not disable unrelated application features.

## Resolution policy

The composition root decides provider order based on actually available capabilities. Recommended order is a verified native RootHide/libjailbreak bridge first, then explicitly configured filesystem fallback. No provider is assumed present merely because a jailbreak is detected.
