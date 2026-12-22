#!/bin/bash
# Shared helpers for the Chim build and release scripts. Sourced by the other
# scripts in this directory. Compatible with the macOS /bin/bash (3.2).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT/build"
APP_NAME="Chim"

log() {
  printf '%s: %s\n' "${LOG_PREFIX:-chim}" "$*"
}

warn() {
  printf '%s: warning: %s\n' "${LOG_PREFIX:-chim}" "$*" >&2
}

die() {
  printf '%s: error: %s\n' "${LOG_PREFIX:-chim}" "$*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required tool not found on PATH: $1"
}

is_placeholder_bundle_id() {
  local lowered
  lowered="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$lowered" in
    ''|*example*|*yourcompany*|*your-company*|*placeholder*|*changeme*|*change-me*|*todo*|*com.chim*|*com.company*|*mycompany*|*test.bundle*) return 0 ;;
  esac
  return 1
}

# validate_bundle_id <bundle-id> <signed|unsigned|test>
validate_bundle_id() {
  local id="${1:-}"
  local mode="${2:-signed}"
  [[ -n "$id" ]] || die "bundle identifier is empty (set BUNDLE_ID)"
  if [[ ! "$id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    die "invalid bundle identifier '$id': expected reverse-DNS form such as com.nikitaparfenovich.Chim"
  fi
  if is_placeholder_bundle_id "$id"; then
    if [[ "$mode" == "signed" ]]; then
      die "bundle identifier '$id' is a placeholder; set BUNDLE_ID to a real reverse-DNS identifier"
    fi
    warn "bundle identifier '$id' looks like a placeholder (allowed only for $mode builds)"
  fi
}

# version_ge <a> <b>: true when dotted numeric version a >= b.
version_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    n = split(a, x, ".");
    m = split(b, y, ".");
    for (i = 1; i <= 3; i++) {
      p = (i <= n) ? x[i] + 0 : 0;
      q = (i <= m) ? y[i] + 0 : 0;
      if (p > q) exit 0;
      if (p < q) exit 1;
    }
    exit 0;
  }'
}
