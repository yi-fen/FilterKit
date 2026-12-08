#!/bin/bash
set -euo pipefail
APP_PATH="${1:?usage: sign-app.sh /path/to/FilterKit.app [app-entitlements.plist] [worker-entitlements.plist]}"
APP_ENTITLEMENTS="${2:-Build/FilterKit.entitlements}"
WORKER_ENTITLEMENTS="${3:-Build/FilterKitWorker.entitlements}"
APP_BUNDLE_ID="com.filterkit.app"
WORKER_BUNDLE_ID="com.filterkit.app.worker"

command -v ldid >/dev/null 2>&1 || { echo "ldid is required" >&2; exit 1; }
test -d "$APP_PATH" || { echo "Application bundle not found: $APP_PATH" >&2; exit 1; }
test -f "$APP_ENTITLEMENTS" || { echo "Application entitlement file not found: $APP_ENTITLEMENTS" >&2; exit 1; }
test -f "$WORKER_ENTITLEMENTS" || { echo "Worker entitlement file not found: $WORKER_ENTITLEMENTS" >&2; exit 1; }
test -f "$APP_PATH/FilterKit" || { echo "Main executable missing" >&2; exit 1; }
test -f "$APP_PATH/Helpers/FilterKitPrivilegedWorker" || { echo "Persona 99 worker missing" >&2; exit 1; }

# Only the parent app receives the private Persona 99 spawn entitlements.
ldid -I"$APP_BUNDLE_ID" -S"$APP_ENTITLEMENTS" "$APP_PATH/FilterKit"
# The one-shot worker has a distinct, explicitly empty entitlement set.
ldid -I"$WORKER_BUNDLE_ID" -S"$WORKER_ENTITLEMENTS" "$APP_PATH/Helpers/FilterKitPrivilegedWorker"

# Sign any remaining Mach-O payloads without inheriting the app's private entitlements.
while IFS= read -r -d '' binary; do
  [[ "$binary" == "$APP_PATH/FilterKit" || "$binary" == "$APP_PATH/Helpers/FilterKitPrivilegedWorker" ]] && continue
  if file "$binary" | grep -q 'Mach-O'; then
    ldid -S "$binary"
  fi
done < <(find "$APP_PATH" -type f -print0)

# Verify final signed entitlements, not merely source plist files.
APP_FINAL_ENTITLEMENTS="${TMPDIR:-/tmp}/filterkit-final-entitlements.$$.plist"
WORKER_FINAL_ENTITLEMENTS="${TMPDIR:-/tmp}/filterkit-worker-entitlements.$$.plist"
trap 'rm -f "$APP_FINAL_ENTITLEMENTS" "$WORKER_FINAL_ENTITLEMENTS"' EXIT
ldid -e "$APP_PATH/FilterKit" > "$APP_FINAL_ENTITLEMENTS"
ldid -e "$APP_PATH/Helpers/FilterKitPrivilegedWorker" > "$WORKER_FINAL_ENTITLEMENTS"
python3 - "$APP_FINAL_ENTITLEMENTS" "$WORKER_FINAL_ENTITLEMENTS" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as stream:
    app = plistlib.load(stream)
with open(sys.argv[2], 'rb') as stream:
    worker = plistlib.load(stream)
required = ('com.apple.private.persona-mgmt', 'com.apple.private.spawn-subsystem-root')
missing = [key for key in required if app.get(key) is not True]
if missing:
    raise SystemExit('Final FilterKit signature is missing required entitlements: ' + ', '.join(missing))
leaked = [key for key in required if worker.get(key) is True]
if leaked:
    raise SystemExit('App-only private entitlements leaked into worker signature: ' + ', '.join(leaked))
PY
