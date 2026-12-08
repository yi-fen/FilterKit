#!/bin/bash
set -euo pipefail
APP_PATH="${1:?usage: sign-app.sh /path/to/FilterKit.app}"
ENTITLEMENTS="${2:-}"
command -v ldid >/dev/null 2>&1 || { echo "ldid is required" >&2; exit 1; }
while IFS= read -r -d '' binary; do
  if file "$binary" | grep -q 'Mach-O'; then
    if [[ -n "$ENTITLEMENTS" && -f "$ENTITLEMENTS" ]]; then
      ldid -S"$ENTITLEMENTS" "$binary"
    else
      ldid -S "$binary"
    fi
  fi
done < <(find "$APP_PATH" -type f -print0)
