#!/bin/bash
# Resolve and validate the Apple Development team used for signed builds.
#
#   scripts/team-id.sh [explicit-team]
#
# A team is eligible only when a valid codesigning identity reported by
# `security find-identity -v -p codesigning` is named "Apple Development: ..."
# AND its certificate (matched by SHA-1) carries a ten-character subject OU.
# The OU is the Team ID used by DEVELOPMENT_TEAM and codesign; the display name
# and its parenthesized identifier are never used to derive it.
#
# Prints the selected team on stdout. Exits non-zero with a diagnostic on
# stderr when no identity, no private key, an ambiguous set of teams, or an
# invalid/unavailable explicit team is involved.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="team-id"

EXPLICIT="${1:-${DEVELOPMENT_TEAM:-}}"

require_command security
require_command openssl

mkdir -p "$BUILD_DIR"
WORK="$(mktemp -d "$BUILD_DIR/.team-id.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

# 1. Valid codesigning identities reported by the system.
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"

# 2. Every Apple Development certificate in the keychains. Valid identities are
#    matched to these certificates by SHA-1, never by display name.
security find-certificate -a -p -c 'Apple Development' > "$WORK/certs.pem" 2>/dev/null || true
awk -v dir="$WORK" '
  /-----BEGIN CERTIFICATE-----/ { n++; file = sprintf("%s/cert-%d.pem", dir, n) }
  n > 0 { print > file }
  /-----END CERTIFICATE-----/ { close(file); file = "" }
  END { print n + 0 > (dir "/count") }
' "$WORK/certs.pem"

: > "$WORK/certs.tsv"
CERT_COUNT="$(cat "$WORK/count" 2>/dev/null || echo 0)"
i=1
while [ "$i" -le "$CERT_COUNT" ]; do
  cert="$WORK/cert-$i.pem"
  i=$((i + 1))
  [ -f "$cert" ] || continue
  fingerprint="$(openssl x509 -in "$cert" -noout -fingerprint -sha1 2>/dev/null | sed -E 's/^.*=//; s/://g' | tr '[:lower:]' '[:upper:]' || true)"
  subject="$(openssl x509 -in "$cert" -noout -subject -nameopt RFC2253 2>/dev/null || true)"
  [ -n "$fingerprint" ] || continue
  # RFC2253 subject: subject=C=US,O=...,OU=TEAMID,CN=... The OU is a plain
  # ten-character token; split on commas and take the first matching OU.
  ou="$(printf '%s\n' "$subject" | sed -E 's/^subject=//' | tr ',' '\n' | sed -nE 's/^OU=([A-Z0-9]{10})$/\1/p' | head -n 1)"
  printf '%s\t%s\n' "$fingerprint" "$ou" >> "$WORK/certs.tsv"
done

# 3. Keep only valid codesigning identities named Apple Development whose
#    certificate resolves to a usable OU.
ELIGIBLE_TEAMS=""
ELIGIBLE_HASHES=""
VALID_APPLE_IDENTITIES=0
while IFS= read -r line; do
  if [[ "$line" =~ ^[[:space:]]*[0-9]+\)[[:space:]]+([0-9A-Fa-f]{40})[[:space:]]+\"(.*)\"$ ]]; then
    sha="$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:lower:]' '[:upper:]')"
    name="${BASH_REMATCH[2]}"
    case "$name" in
      "Apple Development:"*) ;;
      *) continue ;;
    esac
    VALID_APPLE_IDENTITIES=$((VALID_APPLE_IDENTITIES + 1))
    ou="$(awk -F '\t' -v h="$sha" '$1 == h && $2 != "" { print $2; exit }' "$WORK/certs.tsv")"
    if [ -z "$ou" ]; then
      warn "valid identity \"$name\" has no matching Apple Development certificate with a ten-character OU; skipping it"
      continue
    fi
    ELIGIBLE_HASHES="${ELIGIBLE_HASHES}${sha}"$'\n'
    case $'\n'"$ELIGIBLE_TEAMS" in
      *$'\n'"$ou"$'\n'*) ;;
      *) ELIGIBLE_TEAMS="${ELIGIBLE_TEAMS}${ou}"$'\n' ;;
    esac
  fi
done <<< "$IDENTITIES"

UNIQUE_TEAMS="$(printf '%s' "$ELIGIBLE_TEAMS" | sed '/^$/d' | sort -u)"
TEAM_COUNT=0
if [ -n "$UNIQUE_TEAMS" ]; then
  TEAM_COUNT="$(printf '%s\n' "$UNIQUE_TEAMS" | wc -l | tr -d ' ')"
fi

has_any_cert() {
  [ "$CERT_COUNT" -gt 0 ]
}

cert_team_present() {
  awk -F '\t' -v t="$1" '$2 == t { found = 1 } END { exit !found }' "$WORK/certs.tsv"
}

if [ -n "$EXPLICIT" ]; then
  if [[ ! "$EXPLICIT" =~ ^[A-Z0-9]{10}$ ]]; then
    die "invalid DEVELOPMENT_TEAM '$EXPLICIT': expected ten uppercase letters or digits"
  fi
  if printf '%s\n' "$UNIQUE_TEAMS" | grep -qx "$EXPLICIT"; then
    printf '%s\n' "$EXPLICIT"
    exit 0
  fi
  if [ "$TEAM_COUNT" -gt 0 ]; then
    die "DEVELOPMENT_TEAM=$EXPLICIT has no valid Apple Development signing identity for that team (eligible teams: $(printf '%s' "$UNIQUE_TEAMS" | tr '\n' ' ' | sed 's/ $//'))"
  fi
  if has_any_cert && cert_team_present "$EXPLICIT"; then
    die "an Apple Development certificate for team $EXPLICIT exists, but no valid signing identity with a private key is available (missing private key, expired, revoked, or untrusted)"
  fi
  if has_any_cert; then
    die "DEVELOPMENT_TEAM=$EXPLICIT is not available: Apple Development certificate(s) exist but none is a valid private-key identity for that team"
  fi
  die "DEVELOPMENT_TEAM=$EXPLICIT is not available: no Apple Development signing identity found"
fi

if [ "$TEAM_COUNT" -eq 1 ]; then
  printf '%s\n' "$UNIQUE_TEAMS"
  exit 0
fi

if [ "$TEAM_COUNT" -eq 0 ]; then
  if [ "$VALID_APPLE_IDENTITIES" -gt 0 ]; then
    die "no eligible Apple Development signing identity: valid identity name(s) were reported, but none matched an Apple Development certificate with a ten-character subject OU (see warnings above)"
  fi
  if has_any_cert; then
    die "no valid Apple Development signing identity found: Apple Development certificate(s) exist but no valid private-key identity is available (missing private key, expired, revoked, or untrusted); use 'make build-unsigned' for a diagnostic build"
  fi
  die "no Apple Development signing identity found; install a valid development certificate with its private key, or use 'make build-unsigned' for a diagnostic build"
fi

die "multiple eligible Apple Development teams found ($(printf '%s' "$UNIQUE_TEAMS" | tr '\n' ' ' | sed 's/ $//')); select one with DEVELOPMENT_TEAM=<team>"
