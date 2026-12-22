#!/bin/bash
# Validate the build host, full Xcode, macOS SDK, tools, bundle ID and (for
# signed work) the selected Apple Development signing identity.
#
#   scripts/preflight.sh <bundle-id> <team-or-empty> <signed|unsigned|test>
#
# unsigned/test modes never consult the keychain. signed mode resolves and
# validates the team through scripts/team-id.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="preflight"

BUNDLE_ID="${1:-}"
TEAM="${2:-}"
MODE="${3:-signed}"

case "$MODE" in
  signed|unsigned|test) ;;
  *) die "unknown mode '$MODE' (expected signed, unsigned or test)" ;;
esac

[ "$(uname -s)" = "Darwin" ] || die "Chim requires macOS as the build host"

# --- Full Xcode 16+ (never CommandLineTools) --------------------------------
SELECTED="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
case "$SELECTED" in
  */CommandLineTools|*/CommandLineTools/*)
    die "Command Line Tools are selected (${SELECTED}); install Xcode 16 or newer and select it with xcode-select"
    ;;
  *.app/Contents/Developer) ;;
  *)
    die "full Xcode is not selected (xcode-select -p: ${SELECTED:-<none>}); install Xcode 16 or newer"
    ;;
esac

require_command xcodebuild
XCODE_LINE="$(xcodebuild -version 2>/dev/null | head -n 1 || true)"
case "$XCODE_LINE" in
  "Xcode "*) ;;
  *) die "xcodebuild -version did not report a full Xcode (got '${XCODE_LINE:-<empty>}'); check xcode-select and DEVELOPER_DIR" ;;
esac
XCODE_VERSION="${XCODE_LINE#Xcode }"
XCODE_MAJOR="${XCODE_VERSION%%.*}"
if [[ ! "$XCODE_MAJOR" =~ ^[0-9]+$ ]] || [ "$XCODE_MAJOR" -lt 16 ]; then
  die "Xcode 16 or newer is required (found Xcode ${XCODE_VERSION})"
fi

# --- macOS 15+ host ----------------------------------------------------------
HOST_VERSION="$(sw_vers -productVersion 2>/dev/null || true)"
HOST_MAJOR="${HOST_VERSION%%.*}"
if [[ ! "$HOST_MAJOR" =~ ^[0-9]+$ ]] || [ "$HOST_MAJOR" -lt 15 ]; then
  die "macOS 15 or newer is required as the build host (found ${HOST_VERSION:-unknown})"
fi

# --- SDK and tools -----------------------------------------------------------
require_command xcrun
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
[ -n "$SDK_PATH" ] && [ -d "$SDK_PATH" ] || die "macOS SDK not found via xcrun --sdk macosx"
[ -n "$SDK_VERSION" ] || die "could not determine the macOS SDK version"
version_ge "$SDK_VERSION" "14.0" || die "macOS SDK ${SDK_VERSION} is older than the 14.0 deployment target"

xcrun --find swiftc >/dev/null 2>&1 || die "Swift compiler not found in the selected Xcode"
xcrun --find clang >/dev/null 2>&1 || die "Clang not found in the selected Xcode"
for tool in lipo codesign hdiutil ditto plutil security openssl make xmllint python3 shasum; do
  require_command "$tool"
done

# --- Project inputs ----------------------------------------------------------
[ -f "$ROOT/macos/Chim.xcodeproj/project.pbxproj" ] || die "missing Xcode project: macos/Chim.xcodeproj/project.pbxproj"
[ -f "$ROOT/macos/Chim.xcodeproj/xcshareddata/xcschemes/Chim.xcscheme" ] || die "missing shared scheme: macos/Chim.xcodeproj/xcshareddata/xcschemes/Chim.xcscheme"

# --- Bundle identifier -------------------------------------------------------
validate_bundle_id "$BUNDLE_ID" "$MODE"

# --- Signing -----------------------------------------------------------------
if [ "$MODE" = "signed" ]; then
  require_command security
  if ! RESOLVED_TEAM="$("$SCRIPT_DIR/team-id.sh" "$TEAM")"; then
    die "signed preflight failed: no usable Apple Development signing identity (see team-id diagnostic above)"
  fi
  [[ "$RESOLVED_TEAM" =~ ^[A-Z0-9]{10}$ ]] || die "team-id.sh returned an unexpected team value"
  log "OK (Xcode ${XCODE_VERSION}, macOS ${HOST_VERSION} host, SDK ${SDK_VERSION}, bundle ${BUNDLE_ID}, team ${RESOLVED_TEAM}, mode signed)"
  exit 0
fi

if [ "$MODE" = "unsigned" ]; then
  log "OK (Xcode ${XCODE_VERSION}, macOS ${HOST_VERSION} host, SDK ${SDK_VERSION}, bundle ${BUNDLE_ID}, mode unsigned; signing disabled, no identity inspected)"
  exit 0
fi

log "OK (Xcode ${XCODE_VERSION}, macOS ${HOST_VERSION} host, SDK ${SDK_VERSION}, bundle ${BUNDLE_ID}, mode test; local ad-hoc test signing, no identity inspected)"
