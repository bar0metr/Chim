#!/bin/bash
# Verify a finished DMG the way a release check does: verify the image, attach
# it read-only and nobrowse, check that it contains Chim.app and the
# /Applications symlink, then validate the mounted bundle and detach.
#
#   scripts/verify-mount.sh <dmg> <bundle-id> <version> "<archs>" <team|-> <signed|unsigned>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="verify-mount"

DMG="${1:-}"
BUNDLE_ID="${2:-}"
VERSION="${3:-}"
ARCHS="${4:-}"
TEAM="${5:-}"
MODE="${6:-signed}"

case "$MODE" in signed|unsigned) ;; *) die "mode must be signed or unsigned (got '$MODE')" ;; esac
[ -n "$DMG" ] || die "usage: verify-mount.sh <dmg> <bundle-id> <version> \"<archs>\" <team|-> <signed|unsigned>"
[ -f "$DMG" ] || die "DMG not found: $DMG"
[ -n "$ARCHS" ] || die "expected architectures are empty"

DMG_BASENAME="$(basename "$DMG")"
if [ "$MODE" = "signed" ]; then
  case "$DMG_BASENAME" in
    *UNSIGNED*|*unsigned*) die "refusing to verify '${DMG_BASENAME}' as a signed DMG: unsigned diagnostics cannot be promoted" ;;
  esac
else
  case "$DMG_BASENAME" in
    *_UNSIGNED.dmg) ;;
    *) die "unsigned DMG must be labelled *_UNSIGNED.dmg (got '${DMG_BASENAME}')" ;;
  esac
fi

require_command hdiutil
require_command python3

MOUNT_POINT=""
cleanup() {
  if [ -n "$MOUNT_POINT" ]; then
    hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" -force -quiet >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

hdiutil verify "$DMG" >/dev/null || die "hdiutil verify failed for $DMG"
# Attach without a custom mountpoint: hdiutil rejects -mountpoint on some
# secondary-volume locations; the default read-only, nobrowse mount under
# /Volumes is deterministic and the actual path is parsed from -plist.
ATTACH_PLIST="$(hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -plist 2>/dev/null)" || die "could not attach $DMG"
MOUNT_POINT="$(printf '%s' "$ATTACH_PLIST" | python3 -c '
import plistlib
import sys

try:
    data = plistlib.loads(sys.stdin.buffer.read())
except Exception:
    sys.exit(1)
for entity in data.get("system-entities", []):
    point = entity.get("mount-point")
    if point:
        print(point)
        break
')" || MOUNT_POINT=""
if [ -z "$MOUNT_POINT" ] || [ ! -d "$MOUNT_POINT" ]; then
  die "could not determine the mount point for $DMG"
fi

[ -d "$MOUNT_POINT/Chim.app" ] || die "mounted image does not contain Chim.app: $DMG"
[ -L "$MOUNT_POINT/Applications" ] || die "mounted image does not contain an Applications symlink: $DMG"
LINK_TARGET="$(readlink "$MOUNT_POINT/Applications")"
[ "$LINK_TARGET" = "/Applications" ] || die "Applications symlink points to '${LINK_TARGET}', expected /Applications"

"$SCRIPT_DIR/check-bundle.sh" "$MOUNT_POINT/Chim.app" "$BUNDLE_ID" "$VERSION" "$TEAM" "$MODE" "$ARCHS"
"$SCRIPT_DIR/check-architectures.sh" "$MOUNT_POINT/Chim.app/Contents/MacOS/Chim" "$ARCHS"

log "OK (${DMG_BASENAME}: Chim.app + Applications -> /Applications, ${MODE}, archs [${ARCHS}])"
