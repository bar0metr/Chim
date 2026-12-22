#!/bin/bash
# Run Chim's offline Debug test suite.
#
#   scripts/run-tests.sh unit      <bundle-id> <derived-data-dir> <version>
#   scripts/run-tests.sh reference <bundle-id> <derived-data-dir> <version>
#
# unit       runs every test in ChimTests except ReferenceRegressionTests,
#            without touching the fixture.
# reference  validates build/fixtures/Viewer.Russian.chm (size + SHA-256) and
#            runs only ChimTests/ReferenceRegressionTests. The test process
#            receives CHIM_REFERENCE_FIXTURE, CHIM_REFERENCE_SHA256 and
#            CHIM_REFERENCE_SIZE through the shared scheme's TestAction
#            environment (expanded from the build settings passed here).
#
# Tests are built Debug, ad-hoc signed locally (CODE_SIGN_STYLE=Manual,
# CODE_SIGN_IDENTITY=-) with Config/TestHost.entitlements (no App Sandbox) so
# they can read repository fixtures by absolute path. No signing identity or
# development team is discovered.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="test"

MODE="${1:-unit}"
BUNDLE_ID="${2:-com.nikitaparfenovich.Chim}"
DERIVED="${3:-$BUILD_DIR/DerivedData-test}"
VERSION="${4:-0.1.0}"

case "$MODE" in
  unit|reference) ;;
  *) die "unknown test mode '$MODE' (expected unit or reference)" ;;
esac

case "$DERIVED" in
  /*) ;;
  *) DERIVED="$ROOT/$DERIVED" ;;
esac

FIXTURE="$BUILD_DIR/fixtures/Viewer.Russian.chm"
EXPECTED_SIZE=44870
EXPECTED_SHA256=f084418262a7048812c442fd2773c760c90e5473334cb3d7973664a728f5d5a3

if [ "$MODE" = "reference" ]; then
  # Validate the local fixture before invoking xcodebuild so a missing or
  # tampered file fails fast and clearly.
  [ -f "$FIXTURE" ] || die "reference fixture not found: ${FIXTURE#"$ROOT"/}. Place the pinned Viewer.Russian.chm there (44,870 bytes, sha256 ${EXPECTED_SHA256})."
  ACTUAL_SIZE="$(stat -f '%z' "$FIXTURE")"
  [ "$ACTUAL_SIZE" = "$EXPECTED_SIZE" ] || die "reference fixture size mismatch: ${FIXTURE#"$ROOT"/} is ${ACTUAL_SIZE} bytes, expected ${EXPECTED_SIZE} (sha256 ${EXPECTED_SHA256})"
  ACTUAL_SHA256="$(shasum -a 256 "$FIXTURE" | awk '{print $1}')"
  [ "$ACTUAL_SHA256" = "$EXPECTED_SHA256" ] || die "reference fixture SHA-256 mismatch: ${FIXTURE#"$ROOT"/} has ${ACTUAL_SHA256}, expected ${EXPECTED_SHA256}"
  log "reference fixture validated (${EXPECTED_SIZE} bytes, sha256 ${EXPECTED_SHA256})"
fi

"$SCRIPT_DIR/preflight.sh" "$BUNDLE_ID" "" test

TEST_ARCH="$(uname -m)"
case "$TEST_ARCH" in
  arm64|x86_64) ;;
  *) die "unsupported test host architecture '$TEST_ARCH'" ;;
esac

require_command xcodebuild
require_command xcrun

mkdir -p "$BUILD_DIR/logs" "$BUILD_DIR/TestResults"
if [ "$MODE" = "reference" ]; then
  LOG="$BUILD_DIR/logs/test-reference.log"
  RESULT_BUNDLE="$BUILD_DIR/TestResults/reference.xcresult"
else
  LOG="$BUILD_DIR/logs/test.log"
  RESULT_BUNDLE="$BUILD_DIR/TestResults/unit.xcresult"
fi
rm -rf "$RESULT_BUNDLE"

XCODE_ARGS=(
  -project "$ROOT/macos/Chim.xcodeproj"
  -scheme Chim
  -configuration Debug
  -derivedDataPath "$DERIVED"
  -destination "platform=macOS,arch=$TEST_ARCH"
  -resultBundlePath "$RESULT_BUNDLE"
  ARCHS="$TEST_ARCH"
  ONLY_ACTIVE_ARCH=NO
  MARKETING_VERSION="$VERSION"
  CURRENT_PROJECT_VERSION=1
  CHIM_BUNDLE_ID="$BUNDLE_ID"
  CODE_SIGN_STYLE=Manual
  CODE_SIGN_IDENTITY=-
  DEVELOPMENT_TEAM=
  ENABLE_HARDENED_RUNTIME=NO
  CODE_SIGN_ENTITLEMENTS=Config/TestHost.entitlements
)

if [ "$MODE" = "reference" ]; then
  # The shared scheme's TestAction expands these build settings into the
  # CHIM_REFERENCE_* environment variables of the hosted test process.
  XCODE_ARGS+=(
    CHIM_REFERENCE_FIXTURE="$FIXTURE"
    CHIM_REFERENCE_SHA256="$EXPECTED_SHA256"
    CHIM_REFERENCE_SIZE="$EXPECTED_SIZE"
    -only-testing:ChimTests/ReferenceRegressionTests
  )
  log "running ChimTests/ReferenceRegressionTests (Debug, ${TEST_ARCH})"
else
  # ReferenceRegressionTests requires the pinned external fixture; keep it
  # out of the offline unit/integration run. Empty build settings make the
  # scheme's CHIM_REFERENCE_* environment variables expand to empty strings.
  XCODE_ARGS+=(
    CHIM_REFERENCE_FIXTURE=
    CHIM_REFERENCE_SHA256=
    CHIM_REFERENCE_SIZE=
    -skip-testing:ChimTests/ReferenceRegressionTests
  )
  log "running ChimTests except ReferenceRegressionTests (Debug, ${TEST_ARCH})"
fi

set +e
xcodebuild "${XCODE_ARGS[@]}" test 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
set -e
if [ "$STATUS" -ne 0 ]; then
  die "xcodebuild test (${MODE}) failed with status ${STATUS}; see ${LOG#"$ROOT"/}"
fi

# xcodebuild exits 0 when -only-testing selects a class that does not exist
# (0 tests executed), so require a non-empty passing result bundle.
SUMMARY_JSON="$(xcrun xcresulttool get test-results summary --path "$RESULT_BUNDLE" --compact 2>/dev/null || true)"
if [ -z "$SUMMARY_JSON" ]; then
  die "could not read the test result summary from ${RESULT_BUNDLE#"$ROOT"/}"
fi
if ! printf '%s' "$SUMMARY_JSON" | python3 -c '
import json
import sys

mode = sys.argv[1]
data = json.load(sys.stdin)
total = int(data.get("totalTestCount", 0))
passed = int(data.get("passedTests", 0))
failed = int(data.get("failedTests", 0))
result = data.get("result", "")
if total == 0:
    if mode == "reference":
        print("test: error: ReferenceRegressionTests did not run (0 tests executed); the class must exist in the ChimTests target", file=sys.stderr)
    else:
        print("test: error: no tests ran (0 tests executed)", file=sys.stderr)
    sys.exit(1)
if failed != 0 or passed == 0 or result != "Passed":
    print(f"test: error: test result summary is not passing (result={result!r}, total={total}, passed={passed}, failed={failed})", file=sys.stderr)
    sys.exit(1)
print(f"test: OK ({total} tests executed, {passed} passed, result={result})")
' "$MODE"; then
  die "xcodebuild test (${MODE}) did not produce a passing test run; see ${LOG#"$ROOT"/}"
fi
