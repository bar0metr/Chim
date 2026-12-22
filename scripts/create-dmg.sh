#!/bin/bash
# Create a compressed UDZO disk image containing Chim.app and an Applications
# symlink. Staging and the unpublished image live in unique directories under
# repository-root build/ and are removed on exit. The final DMG path is only
# replaced after the new image has been created and verified.
#
#   scripts/create-dmg.sh <app> <dmg> <volume-name>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="create-dmg"

APP="${1:-}"
DMG="${2:-}"
VOLNAME="${3:-Chim}"

[ -n "$APP" ] || die "usage: create-dmg.sh <app> <dmg> <volume-name>"
[ -d "$APP" ] || die "app bundle not found: $APP"
[ -n "$DMG" ] || die "destination DMG path is empty"
[ -n "$VOLNAME" ] || die "volume name is empty"
[ ! -d "$DMG" ] || die "destination DMG path is a directory: $DMG"

# Resolve relative paths before any directory changes.
APP="$(cd "$APP" && pwd)"
case "$DMG" in
  /*) ;;
  *) DMG="$(pwd)/$DMG" ;;
esac

require_command ditto
require_command hdiutil

mkdir -p "$BUILD_DIR" "$(dirname "$DMG")"
STAGE="$(mktemp -d "$BUILD_DIR/dmg-stage.XXXXXX")"
OUT="$(mktemp -d "$BUILD_DIR/dmg-out.XXXXXX")"
cleanup() {
  rm -rf "$STAGE" "$OUT"
}
trap cleanup EXIT

# Stage: app bundle via ditto, plus an Applications symlink.
ditto "$APP" "$STAGE/Chim.app"
ln -s /Applications "$STAGE/Applications"

TMP_DMG="$OUT/image.dmg"
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -ov -format UDZO "$TMP_DMG"
hdiutil verify "$TMP_DMG"

# Publish only after success. mv within the repository build filesystem is an
# atomic rename, so a failed run never leaves a half-written final image.
mv -f "$TMP_DMG" "$DMG"

log "OK (${DMG}; volume '${VOLNAME}')"
