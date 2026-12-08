#!/bin/bash
# Build the release binary and sign it with a stable identifier, the hardened runtime and
# the entitlements in Support/. Uses a Developer ID Application identity when one is in the
# keychain (or MACMCP_SIGN_IDENTITY is set); otherwise falls back to an ad-hoc signature.
#
#   scripts/sign.sh            # build + sign, prints the binary path
#   MACMCP_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/sign.sh
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTIFIER="com.stunthamster.macmcp"
ENTITLEMENTS="Support/MacMCP.entitlements"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/MacMCP"

IDENTITY="${MACMCP_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi

if [[ -n "$IDENTITY" ]]; then
  echo "Signing with: $IDENTITY" >&2
  codesign --force --timestamp --options runtime --identifier "$IDENTIFIER" \
    --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$BIN"
else
  echo "No Developer ID identity found; using an ad-hoc signature." >&2
  codesign --force --options runtime --identifier "$IDENTIFIER" \
    --entitlements "$ENTITLEMENTS" --sign - "$BIN"
fi

codesign --verify --strict --verbose=2 "$BIN" >&2
echo "$BIN"
