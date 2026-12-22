#!/bin/bash
# Verify a built or staged Chim.app bundle.
#
#   scripts/check-bundle.sh <app> <bundle-id> <version> <team|-> <signed|unsigned> [expected-archs]
#
# Checks bundle structure, Info.plist metadata, executable, bundle identifier,
# marketing version, bundled resources and signing state. When expected-archs
# is given (for example "arm64" or "arm64 x86_64") the executable's exact
# slices are verified with lipo via check-architectures.sh. signed mode
# requires a valid signature
# with an Apple Development authority whose TeamIdentifier equals <team>.
# unsigned mode accepts only an unsigned bundle (a linker ad-hoc signature on
# the executable is not an Apple identity) and rejects any identity signature.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="check-bundle"

APP="${1:-}"
BUNDLE_ID="${2:-}"
VERSION="${3:-}"
TEAM="${4:-}"
MODE="${5:-signed}"
EXPECTED_ARCHS="${6:-}"

case "$MODE" in signed|unsigned) ;; *) die "mode must be signed or unsigned (got '$MODE')" ;; esac
[ -n "$APP" ] || die "usage: check-bundle.sh <app> <bundle-id> <version> <team|-> <signed|unsigned>"
[ -d "$APP" ] || die "app bundle not found: $APP"
[ -n "$BUNDLE_ID" ] || die "bundle identifier is empty"
[ -n "$VERSION" ] || die "expected version is empty"

BASENAME="$(basename "$APP")"
if [ "$MODE" = "signed" ]; then
  case "$BASENAME" in
    *UNSIGNED*|*unsigned*) die "refusing to validate '${BASENAME}' as a signed artifact: unsigned diagnostics cannot be promoted" ;;
  esac
  [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || die "signed mode requires a ten-character team (got '${TEAM:-<empty>}')"
else
  [ "$TEAM" = "-" ] || [ -z "$TEAM" ] || die "unsigned mode takes '-' or an empty team (got '$TEAM')"
fi

PLIST="$APP/Contents/Info.plist"
[ -f "$PLIST" ] || die "Info.plist missing from bundle: $PLIST"
plutil -lint "$PLIST" >/dev/null 2>&1 || die "Info.plist is not a valid plist: $PLIST"

pb() {
  /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true
}

EXEC_NAME="$(pb CFBundleExecutable)"
[ -n "$EXEC_NAME" ] || die "CFBundleExecutable is missing from Info.plist"
[ "$EXEC_NAME" = "Chim" ] || die "unexpected CFBundleExecutable '${EXEC_NAME}' (expected Chim)"
EXEC="$APP/Contents/MacOS/$EXEC_NAME"
[ -f "$EXEC" ] || die "executable missing: $EXEC"
[ -x "$EXEC" ] || die "executable is not executable: $EXEC"

ACTUAL_ID="$(pb CFBundleIdentifier)"
[ "$ACTUAL_ID" = "$BUNDLE_ID" ] || die "bundle identifier mismatch: bundle has '${ACTUAL_ID:-<missing>}', expected '${BUNDLE_ID}'"

ACTUAL_VERSION="$(pb CFBundleShortVersionString)"
[ "$ACTUAL_VERSION" = "$VERSION" ] || die "marketing version mismatch: bundle has '${ACTUAL_VERSION:-<missing>}', expected '${VERSION}'"

BUILD_VERSION="$(pb CFBundleVersion)"
[[ "$BUILD_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "CFBundleVersion is missing or invalid ('${BUILD_VERSION:-<missing>}')"

[ "$(pb CFBundleDisplayName)" = "Chim" ] || die "CFBundleDisplayName must be Chim (got '$(pb CFBundleDisplayName)')"
[ "$(pb CFBundleName)" = "Chim" ] || die "CFBundleName must be Chim (got '$(pb CFBundleName)')"
[ "$(pb CFBundlePackageType)" = "APPL" ] || die "CFBundlePackageType must be APPL"
[ "$(pb LSMinimumSystemVersion)" = "14.0" ] || die "LSMinimumSystemVersion must be 14.0 (got '$(pb LSMinimumSystemVersion)')"
[ "$(pb NSPrincipalClass)" = "NSApplication" ] || die "NSPrincipalClass must be NSApplication"
[ "$(pb LSApplicationCategoryType)" = "public.app-category.reference" ] || die "LSApplicationCategoryType must be public.app-category.reference"

DOC_ROLE="$(pb CFBundleDocumentTypes:0:CFBundleTypeRole)"
DOC_RANK="$(pb CFBundleDocumentTypes:0:LSHandlerRank)"
DOC_TYPE="$(pb 'CFBundleDocumentTypes:0:LSItemContentTypes:0')"
[ "$DOC_ROLE" = "Viewer" ] || die "CFBundleDocumentTypes role must be Viewer (got '${DOC_ROLE:-<missing>}')"
[ "$DOC_RANK" = "Alternate" ] || die "CFBundleDocumentTypes LSHandlerRank must be Alternate (got '${DOC_RANK:-<missing>}')"
[ "$DOC_TYPE" = "com.microsoft.chm" ] || die "document content type must be com.microsoft.chm (got '${DOC_TYPE:-<missing>}')"

# Required runtime resources compiled/copied from macos/Chim/Resources.
RES="$APP/Contents/Resources"
[ -d "$RES" ] || die "Contents/Resources missing from bundle: $APP"
for locale in en ru; do
  STRINGS="$RES/$locale.lproj/Localizable.strings"
  [ -s "$STRINGS" ] || die "missing compiled localization table: Contents/Resources/$locale.lproj/Localizable.strings"
  plutil -lint "$STRINGS" >/dev/null 2>&1 || die "compiled localization table is not a valid strings file: $locale.lproj/Localizable.strings"
done
[ -s "$RES/Assets.car" ] || die "compiled asset catalog missing: Contents/Resources/Assets.car"
[ -s "$RES/AppIcon.icns" ] || die "compiled app icon missing: Contents/Resources/AppIcon.icns"
for notice in LICENSE.txt THIRD_PARTY_NOTICES.txt; do
  if [ ! -s "$RES/$notice" ] && [ ! -s "$RES/Licenses/$notice" ]; then
    die "bundled license text missing: Contents/Resources/$notice (or Licenses/$notice)"
  fi
done

if [ -n "$EXPECTED_ARCHS" ]; then
  "$SCRIPT_DIR/check-architectures.sh" "$EXEC" "$EXPECTED_ARCHS"
fi

if [ "$MODE" = "signed" ]; then
  VERIFY_OUT="$(codesign --verify --deep --strict --verbose=2 "$APP" 2>&1)" || {
    printf '%s\n' "$VERIFY_OUT" >&2
    die "codesign --verify --deep --strict failed for $APP"
  }
  INFO="$(codesign -dv --verbose=4 "$APP" 2>&1)" || die "codesign -dv failed for $APP"
  ACTUAL_TEAM="$(printf '%s\n' "$INFO" | sed -nE 's/^TeamIdentifier=(.*)$/\1/p' | head -n 1)"
  [ "$ACTUAL_TEAM" = "$TEAM" ] || die "TeamIdentifier mismatch: bundle reports '${ACTUAL_TEAM:-<none>}', expected '${TEAM}'"
  if ! printf '%s\n' "$INFO" | grep -q '^Authority=Apple Development:'; then
    die "bundle is not signed with an Apple Development identity (expected Authority=Apple Development: ...)"
  fi
  if printf '%s\n' "$INFO" | grep -q '^Signature=adhoc'; then
    die "bundle carries only an ad-hoc signature; an Apple Development identity signature is required"
  fi
  SIGNED_ID="$(printf '%s\n' "$INFO" | sed -nE 's/^Identifier=(.*)$/\1/p' | head -n 1)"
  [ "$SIGNED_ID" = "$BUNDLE_ID" ] || die "codesign Identifier '${SIGNED_ID:-<none>}' does not match bundle identifier '${BUNDLE_ID}'"

  # The embedded entitlements must match the Release contract: App Sandbox,
  # user-selected read/write files for explicit attachment saves, app-scope bookmarks and network.client
  # strictly for WebKit's out-of-process XPC (WebContent dies on launch under
  # the sandbox without it, even for local chim:// content).
  require_command python3
  ENTITLEMENTS_XML="$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)"
  [ -n "$ENTITLEMENTS_XML" ] || die "signed bundle has no embedded entitlements"
  printf '%s' "$ENTITLEMENTS_XML" | python3 -c '
import plistlib
import sys

try:
    ent = plistlib.loads(sys.stdin.buffer.read())
except Exception as exc:
    print(f"check-bundle: error: embedded entitlements are not a valid plist: {exc}", file=sys.stderr)
    sys.exit(1)
required = [
    "com.apple.security.app-sandbox",
    "com.apple.security.files.user-selected.read-write",
    "com.apple.security.files.bookmarks.app-scope",
    "com.apple.security.network.client",
]
for key in required:
    if ent.get(key) is not True:
        print(f"check-bundle: error: signed bundle is missing required entitlement {key}", file=sys.stderr)
        sys.exit(1)
forbidden = [
    "com.apple.security.network.server",
    "com.apple.security.files.user-selected.read-only",
    "com.apple.security.cs.allow-jit",
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.automation.apple-events",
]
for key in forbidden:
    if ent.get(key) is True:
        print(f"check-bundle: error: signed bundle has forbidden entitlement {key}", file=sys.stderr)
        sys.exit(1)
' || die "embedded entitlements do not satisfy the signed release contract"

  log "OK (signed; bundle=${BUNDLE_ID}, version=${VERSION}, build=${BUILD_VERSION}, team=${TEAM}; sandbox entitlements verified)"
  exit 0
fi

# --- unsigned diagnostic -----------------------------------------------------
# codesign -dv exits non-zero for an unsigned bundle. A linker ad-hoc signature
# on the Mach-O executable is tolerated, but any certificate authority or team
# identifier means the artifact is actually signed and must not be labelled
# UNSIGNED.
BUNDLE_INFO="$(codesign -dv --verbose=4 "$APP" 2>&1 || true)"
if printf '%s\n' "$BUNDLE_INFO" | grep -q '^Authority='; then
  die "unsigned artifact is signed with a certificate authority: refusing to treat it as UNSIGNED"
fi
ACTUAL_TEAM="$(printf '%s\n' "$BUNDLE_INFO" | sed -nE 's/^TeamIdentifier=(.*)$/\1/p' | head -n 1)"
if [ -n "$ACTUAL_TEAM" ] && [ "$ACTUAL_TEAM" != "not set" ]; then
  die "unsigned artifact reports TeamIdentifier=${ACTUAL_TEAM}: refusing to treat it as UNSIGNED"
fi
if printf '%s\n' "$BUNDLE_INFO" | grep -q '^Identifier=.*' && ! printf '%s\n' "$BUNDLE_INFO" | grep -q 'not signed at all'; then
  if ! printf '%s\n' "$BUNDLE_INFO" | grep -q '^Signature=adhoc'; then
    die "unexpected signature state on unsigned artifact (no ad-hoc marker in codesign report)"
  fi
fi

EXEC_INFO="$(codesign -dv --verbose=4 "$EXEC" 2>&1 || true)"
if printf '%s\n' "$EXEC_INFO" | grep -q '^Authority='; then
  die "unsigned executable is signed with a certificate authority: refusing to treat it as UNSIGNED"
fi
EXEC_TEAM="$(printf '%s\n' "$EXEC_INFO" | sed -nE 's/^TeamIdentifier=(.*)$/\1/p' | head -n 1)"
if [ -n "$EXEC_TEAM" ] && [ "$EXEC_TEAM" != "not set" ]; then
  die "unsigned executable reports TeamIdentifier=${EXEC_TEAM}: refusing to treat it as UNSIGNED"
fi

[ ! -d "$APP/Contents/_CodeSignature" ] || warn "unsigned bundle contains Contents/_CodeSignature (ad-hoc only; not an Apple identity)"

log "OK (UNSIGNED diagnostic; bundle=${BUNDLE_ID}, version=${VERSION}, build=${BUILD_VERSION})"
