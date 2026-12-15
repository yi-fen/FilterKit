#!/bin/bash
set -euo pipefail

APP_PATH="${1:?usage: sign-app-ldid.sh /path/to/FilterKit.app entitlements.plist}"
ENTITLEMENTS="${2:?usage: sign-app-ldid.sh /path/to/FilterKit.app entitlements.plist}"
[[ -d "$APP_PATH" && -f "$APP_PATH/Info.plist" && -f "$ENTITLEMENTS" ]] || {
  echo "Missing app bundle, Info.plist, or entitlements" >&2; exit 2;
}
command -v ldid >/dev/null 2>&1 || { echo "ldid is required" >&2; exit 2; }
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist")"
MAIN_BINARY="$APP_PATH/$EXECUTABLE"
[[ -f "$MAIN_BINARY" ]] || { echo "Missing executable: $MAIN_BINARY" >&2; exit 2; }

signed=0
while IFS= read -r -d '' candidate; do
  if file -b "$candidate" | grep -q 'Mach-O'; then
    if [[ "$candidate" == "$MAIN_BINARY" ]]; then
      ldid -S"$ENTITLEMENTS" "$candidate"
    else
      ldid -S "$candidate"
    fi
    signed=$((signed + 1))
  fi
done < <(find "$APP_PATH" -type f -print0)
[[ "$signed" -gt 0 ]] || { echo "No Mach-O binaries found" >&2; exit 3; }
file "$MAIN_BINARY" | grep -q 'Mach-O' || { echo "Main executable is not Mach-O" >&2; exit 3; }
ldid -e "$MAIN_BINARY" > "${RUNNER_TEMP:-/tmp}/filterkit-entitlements.plist"
for entitlement in platform-application com.apple.private.security.no-sandbox com.apple.private.persona-mgmt; do
  grep -q "$entitlement" "${RUNNER_TEMP:-/tmp}/filterkit-entitlements.plist" || {
    echo "Missing required entitlement: $entitlement" >&2; exit 4;
  }
done
echo "Signed $signed Mach-O binary/binaries; selected entitlement payload verified."
