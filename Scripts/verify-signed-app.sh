#!/bin/bash
set -euo pipefail

APP_PATH="${1:?usage: verify-signed-app.sh /path/to/FilterKit.app}"
APP_BUNDLE_ID="com.filterkit.app"
WORKER_BUNDLE_ID="com.filterkit.app.worker"
APP_BINARY="$APP_PATH/FilterKit"
WORKER_BINARY="$APP_PATH/Helpers/FilterKitPrivilegedWorker"

for tool in ldid file lipo python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Required verification tool missing: $tool" >&2; exit 1; }
done

test -d "$APP_PATH" || { echo "Application bundle missing: $APP_PATH" >&2; exit 1; }
test -x "$APP_BINARY" || { echo "Main executable missing or not executable: $APP_BINARY" >&2; exit 1; }
test -x "$WORKER_BINARY" || { echo "Worker executable missing or not executable: $WORKER_BINARY" >&2; exit 1; }

python3 - "$APP_PATH/Info.plist" "$APP_BUNDLE_ID" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as stream:
    info = plistlib.load(stream)
if info.get('CFBundleIdentifier') != sys.argv[2]:
    raise SystemExit('Unexpected app CFBundleIdentifier')
if info.get('CFBundleExecutable') != 'FilterKit':
    raise SystemExit('Unexpected app CFBundleExecutable')
PY

for binary in "$APP_BINARY" "$WORKER_BINARY"; do
  file "$binary" | grep -q 'Mach-O' || { echo "Not a Mach-O executable: $binary" >&2; exit 1; }
  lipo "$binary" -verify_arch arm64 >/dev/null || { echo "Missing arm64 slice: $binary" >&2; exit 1; }
done

APP_ENTITLEMENTS="$(mktemp "${TMPDIR:-/tmp}/filterkit-app-entitlements.XXXXXX.plist")"
WORKER_ENTITLEMENTS="$(mktemp "${TMPDIR:-/tmp}/filterkit-worker-entitlements.XXXXXX.plist")"
trap 'rm -f "$APP_ENTITLEMENTS" "$WORKER_ENTITLEMENTS"' EXIT
ldid -e "$APP_BINARY" > "$APP_ENTITLEMENTS"
ldid -e "$WORKER_BINARY" > "$WORKER_ENTITLEMENTS"
python3 - "$APP_ENTITLEMENTS" "$WORKER_ENTITLEMENTS" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as stream:
    app = plistlib.load(stream)
with open(sys.argv[2], 'rb') as stream:
    worker = plistlib.load(stream)
required = ('com.apple.private.persona-mgmt', 'com.apple.private.spawn-subsystem-root')
missing = [key for key in required if app.get(key) is not True]
if missing:
    raise SystemExit('App signature missing required Persona 99 entitlements: ' + ', '.join(missing))
leaked = [key for key in required if worker.get(key) is True]
if leaked:
    raise SystemExit('Worker signature contains app-only entitlements: ' + ', '.join(leaked))
PY

printf 'Verified signed app bundle: %s\n' "$APP_PATH"
printf '  App:    arm64 Mach-O; required Persona 99 entitlements present\n'
printf '  Worker: arm64 Mach-O; app-only Persona 99 entitlements absent\n'
