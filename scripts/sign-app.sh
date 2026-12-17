#!/usr/bin/env bash
# Signs an app bundle with the fixed local identity so unchanged rebuilds keep
# the same CDHash, which is what the Keychain ACL is bound to.

set -euo pipefail

CN="TokenTracker Local Signing"
KEYCHAIN="$HOME/Library/Keychains/tokentracker-signing.keychain-db"
PASSWORD_FILE="$HOME/Library/Application Support/TokenTrackerSigning/keychain-password"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

APP_PATH="${1:-}"
[[ -n "$APP_PATH" ]] || die "usage: $0 <path/to/TokenTracker.app>"
shift
[[ -d "$APP_PATH" ]] || die "not an app bundle: $APP_PATH"
[[ -f "$PASSWORD_FILE" ]] || die "signing identity not set up; run scripts/setup-signing-identity.sh first"
IDENTITIES="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
grep -Fq "\"$CN\"" <<< "$IDENTITIES" \
  || die "identity '$CN' missing from $KEYCHAIN; rerun scripts/setup-signing-identity.sh"

security unlock-keychain -p "$(cat "$PASSWORD_FILE")" "$KEYCHAIN" >/dev/null

codesign --force --deep --timestamp=none --sign "$CN" --keychain "$KEYCHAIN" "$@" "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

echo "Signed: $APP_PATH"
codesign -dvvv "$APP_PATH" 2>&1 | grep -E '^(Identifier|Authority|CDHash|Signature|TeamIdentifier)='
codesign -d -r- "$APP_PATH" 2>&1 | grep -E '^designated =>' || true
