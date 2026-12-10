#!/bin/bash
# FilterKit Rootless -> RootHide DEB conversion.
# This implementation is independently written, using the conversion behavior
# documented by RootHide Patcher as a compatibility reference.
set -euo pipefail
shopt -s dotglob

INPUT="${1:?input DEB required}"
OUTPUT="${2:?output DEB required}"
OTOOL="${3:-$(command -v otool || true)}"
INSTALL_NAME_TOOL="${4:-$(command -v install_name_tool || true)}"

command -v dpkg-deb >/dev/null 2>&1 || { echo "dpkg-deb unavailable" >&2; exit 20; }
[ -n "$OTOOL" ] && [ -x "$OTOOL" ] || { echo "otool unavailable (RootHide conversion requires cctools otool)" >&2; exit 21; }
[ -n "$INSTALL_NAME_TOOL" ] && [ -x "$INSTALL_NAME_TOOL" ] || { echo "install_name_tool unavailable (RootHide conversion requires cctools install_name_tool)" >&2; exit 22; }
command -v ldid >/dev/null 2>&1 || { echo "ldid unavailable" >&2; exit 23; }
command -v file >/dev/null 2>&1 || { echo "file unavailable" >&2; exit 24; }
command -v sed >/dev/null 2>&1 || { echo "sed unavailable" >&2; exit 25; }
command -v awk >/dev/null 2>&1 || { echo "awk unavailable" >&2; exit 26; }
command -v find >/dev/null 2>&1 || { echo "find unavailable" >&2; exit 27; }
command -v plutil >/dev/null 2>&1 || { echo "plutil unavailable" >&2; exit 28; }

ARCH="$(dpkg-deb -f "$INPUT" Architecture)"
case "$ARCH" in
  iphoneos-arm64) TARGET_ARCH="iphoneos-arm64e" ;;
  *) echo "Direct RootHide conversion only accepts iphoneos-arm64 Rootless packages: $ARCH" >&2; exit 26 ;;
esac

WORK_PARENT="$(dirname "$OUTPUT")"
mkdir -p "$WORK_PARENT"
WORK="$(mktemp -d "$WORK_PARENT/filterkit-roothide.XXXXXX")"
OLD="$WORK/source"
NEW="$WORK/converted"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT INT TERM
mkdir -p "$OLD" "$NEW"
dpkg-deb -R "$INPUT" "$OLD"
test -f "$OLD/DEBIAN/control" || { echo "DEBIAN/control missing" >&2; exit 27; }
if [ ! -d "$OLD/var/jb" ]; then
  echo "Package has no /var/jb payload; refusing to guess a RootHide layout" >&2
  exit 28
fi

# Rootless bootstrap payload /var/jb/* becomes the RootHide package-root payload.
if [ -d "$OLD/var/jb" ]; then
  cp -a "$OLD/var/jb/." "$NEW/"
  rm -rf "$OLD/var/jb"
  rmdir "$OLD/var" 2>/dev/null || true
fi

# Keep all remaining root-filesystem payload under rootfs/, as required by RootHide.
for item in "$OLD"/*; do
  [ -e "$item" ] || continue
  [ "$(basename "$item")" = "DEBIAN" ] && continue
  mkdir -p "$NEW/rootfs"
  mv "$item" "$NEW/rootfs/"
done
mv "$OLD/DEBIAN" "$NEW/DEBIAN"
rmdir "$OLD" 2>/dev/null || true

# Convert LC_RPATH and dylib load commands from the rootless jbroot prefix to
# RootHide's loader-relative .jbroot resolver. Never rewrite arbitrary strings.
patch_macho() {
  local binary="$1" line old new changed=0
  local deps rpaths
  deps="$("$OTOOL" -L "$binary" 2>/dev/null | tail -n +2 || true)"
  while IFS= read -r line; do
    old="${line%% (*}"
    old="$(printf '%s' "$old" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    case "$old" in
      /var/jb/*)
        new="@loader_path/.jbroot/${old#/var/jb/}"
        if ! "$INSTALL_NAME_TOOL" -change "$old" "$new" "$binary" 2>/dev/null; then
          ldid -s "$binary"
          "$INSTALL_NAME_TOOL" -change "$old" "$new" "$binary"
        fi
        changed=1
        ;;
    esac
  done <<< "$deps"

  rpaths="$("$OTOOL" -l "$binary" 2>/dev/null | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { want=1; next }
    want && $1 == "path" { sub(/^path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset.*$/, ""); print; want=0 }
  ' || true)"
  while IFS= read -r old; do
    [ -n "$old" ] || continue
    case "$old" in
      /var/jb/*)
        new="@loader_path/.jbroot/${old#/var/jb/}"
        if ! "$INSTALL_NAME_TOOL" -rpath "$old" "$new" "$binary" 2>/dev/null; then
          ldid -s "$binary"
          "$INSTALL_NAME_TOOL" -rpath "$old" "$new" "$binary"
        fi
        changed=1
        ;;
    esac
  done <<< "$rpaths"

  # RootHide requires a fresh ad-hoc signature after Mach-O load-command changes.
  ldid -Hsha256 -S "$binary"
}

while IFS= read -r -d '' candidate; do
  description="$(file -b "$candidate" 2>/dev/null || true)"
  case "$description" in
    *Mach-O*)
      patch_macho "$candidate"
      case "$description" in
        *executable*) ldid -Hsha256 -M "-S$(dirname "$0")/roothide-conversion.entitlements" "$candidate" ;;
      esac
      ;;
  esac
done < <(find "$NEW" -type f -print0)

# Rewrite package architecture and RootHide conflict naming without altering
# unrelated control metadata or package dependencies.
awk -v arch="$TARGET_ARCH" '
  BEGIN { done=0 }
  /^Architecture:[[:space:]]*/ { print "Architecture: " arch; done=1; next }
  /^Conflicts:/ { gsub(/roothide/, "r-o-o-t-l-e-s-s-") }
  { print }
  END { if (!done) exit 1 }
' "$NEW/DEBIAN/control" > "$NEW/DEBIAN/control.tmp"
mv "$NEW/DEBIAN/control.tmp" "$NEW/DEBIAN/control"

# RootHide's rootfs layout needs package maintainer scripts to refer to rootfs
# locations. Apply only to known maintainer script entry points.
for script in preinst postinst prerm postrm extrainst_; do
  path="$NEW/DEBIAN/$script"
  [ -f "$path" ] || continue
  sed -i \
    -e 's|/var/jb/|/-var/jb/-|g' \
    -e 's|/var/jb|/-var/jb-|g' \
    -e 's| /Applications/| /rootfs/Applications/|g' \
    -e 's| /Library/| /rootfs/Library/|g' \
    -e 's| /private/| /rootfs/private/|g' \
    -e 's| /System/| /rootfs/System/|g' \
    -e 's| /sbin/| /rootfs/sbin/|g' \
    -e 's| /bin/| /rootfs/bin/|g' \
    -e 's| /etc/| /rootfs/etc/|g' \
    -e 's| /lib/| /rootfs/lib/|g' \
    -e 's| /usr/| /rootfs/usr/|g' \
    -e 's| /var/| /rootfs/var/|g' \
    -e 's|DIR="/Library/|DIR="/rootfs/Library/|g' \
    -e 's|^#![[:space:]]*/rootfs/|#! /|g' \
    -e 's|/-var/jb/-|/|g' \
    -e 's|/-var/jb-|/var/jb|g' \
    -e 's|iphoneos-arm64|iphoneos-arm64e|g' "$path"
done

# Preserve RootHide's special rootfs plist conventions used by launch daemons
# and libSandy configuration bundles. Ordinary ElleKit Filter plists are untouched.
while IFS= read -r -d '' plist; do
  relative="/${plist#"$NEW"/}"
  case "$relative" in
    /rootfs/Library/LaunchDaemons/*)
      plutil -convert xml1 "$plist" >/dev/null 2>&1 || { echo "Unable to convert plist to XML: $plist" >&2; exit 29; }
      sed -i 's|/var/jb/|/|g' "$plist"
      ;;
    /rootfs/Library/libSandy/*)
      plutil -convert xml1 "$plist" >/dev/null 2>&1 || { echo "Unable to convert plist to XML: $plist" >&2; exit 29; }
      sed -i \
        -e 's|/var/jb/|/-var/jb/-|g' \
        -e 's|/var/jb|/-var/jb-|g' \
        -e 's|>/<|>/rootfs/<|g' \
        -e 's|>/Applications/|>/rootfs/Applications/|g' \
        -e 's|>/Library/|>/rootfs/Library/|g' \
        -e 's|>/private/|>/rootfs/private/|g' \
        -e 's|>/System/|>/rootfs/System/|g' \
        -e 's|>/sbin/|>/rootfs/sbin/|g' \
        -e 's|>/bin/|>/rootfs/bin/|g' \
        -e 's|>/etc/|>/rootfs/etc/|g' \
        -e 's|>/lib/|>/rootfs/lib/|g' \
        -e 's|>/usr/|>/rootfs/usr/|g' \
        -e 's|>/var/|>/rootfs/var/|g' \
        -e 's|/-var/jb/-|/|g' \
        -e 's|/-var/jb-|/var/jb|g' "$plist"
      ;;
  esac
done < <(find "$NEW" -type f -name '*.plist' -print0)

find "$NEW" -name '.DS_Store' -delete
rm -f "$OUTPUT"
dpkg-deb -Zzstd -b "$NEW" "$OUTPUT"
test -s "$OUTPUT"
echo "Rootless-to-RootHide conversion completed: $ARCH -> $TARGET_ARCH"
