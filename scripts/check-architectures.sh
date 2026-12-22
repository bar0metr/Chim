#!/bin/bash
# Verify that a Mach-O binary contains exactly the expected architecture slices.
#
#   scripts/check-architectures.sh <binary> "arm64 x86_64"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="check-architectures"

BIN="${1:-}"
EXPECTED="${2:-}"

[ -n "$BIN" ] || die "usage: check-architectures.sh <binary> \"arm64 x86_64\""
[ -f "$BIN" ] || die "binary not found: $BIN"
[ -n "$EXPECTED" ] || die "expected architecture list is empty"

require_command lipo

ACTUAL_RAW="$(lipo -archs "$BIN" 2>/dev/null)" || die "lipo could not read architectures from $BIN"
normalize() {
  printf '%s\n' "$1" | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ *$//'
}
ACTUAL_NORM="$(normalize "$ACTUAL_RAW")"
EXPECTED_NORM="$(normalize "$EXPECTED")"

# Reject duplicate entries in the expectation as well as any mismatch.
EXPECTED_COUNT="$(printf '%s\n' "$EXPECTED" | tr ' ' '\n' | sed '/^$/d' | wc -l | tr -d ' ')"
EXPECTED_UNIQUE_COUNT="$(printf '%s\n' "$EXPECTED" | tr ' ' '\n' | sed '/^$/d' | sort -u | wc -l | tr -d ' ')"
[ "$EXPECTED_COUNT" = "$EXPECTED_UNIQUE_COUNT" ] || die "duplicate architectures in expectation: [$EXPECTED]"

if [ "$ACTUAL_NORM" != "$EXPECTED_NORM" ]; then
  die "architecture mismatch for $BIN: expected [$EXPECTED_NORM], got [$ACTUAL_NORM]"
fi

log "OK (${ACTUAL_NORM}) for $(basename "$BIN")"
