#!/usr/bin/env bash
#
# Creates or reuses the local self-signed code-signing identity so every build
# gets the same certificate. The private key stays in this Mac's keychain; only
# the CN below is referenced by the repo.

set -euo pipefail

CN="TokenTracker Local Signing"
KEYCHAIN="$HOME/Library/Keychains/tokentracker-signing.keychain-db"
STATE_DIR="$HOME/Library/Application Support/TokenTrackerSigning"
PASSWORD_FILE="$STATE_DIR/keychain-password"

log() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

RESET="false"
case "${1:-}" in
  --reset) RESET="true" ;;
  "") ;;
  *) die "usage: $0 [--reset]" ;;
esac

identity_exists() {
  local listing
  listing="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null || true)"
  grep -Fq "\"$CN\"" <<< "$listing"
}

if [[ "$RESET" == "true" ]]; then
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
fi

if [[ -f "$KEYCHAIN" ]] && identity_exists; then
  [[ -f "$PASSWORD_FILE" ]] || die "identity exists but $PASSWORD_FILE is missing; delete $KEYCHAIN and rerun this script to rebuild it"
  log "Reusing existing identity: $CN"
  log "Keychain: $KEYCHAIN"
  exit 0
fi

# A keychain without the identity has nothing worth keeping (e.g. an interrupted run).
if [[ -f "$KEYCHAIN" ]]; then
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
fi

OPENSSL_BIN="${OPENSSL_BIN:-$(command -v openssl || true)}"
[[ -n "$OPENSSL_BIN" ]] || die "openssl not found (install OpenSSL 3+ or set OPENSSL_BIN)"
# macOS Security.framework cannot read PKCS#12 files written with modern defaults.
"$OPENSSL_BIN" pkcs12 -export -help 2>&1 | grep -q -- '-legacy' \
  || die "$OPENSSL_BIN cannot write legacy PKCS#12; install OpenSSL 3+ (brew install openssl) or set OPENSSL_BIN"

umask 077
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tokentracker-signing.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

cat > "$TMP_DIR/openssl.cnf" <<'EOF'
[ req ]
distinguished_name = dn
prompt = no
x509_extensions = ext
[ dn ]
CN = TokenTracker Local Signing
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$TMP_DIR/key.pem" -out "$TMP_DIR/cert.pem" -config "$TMP_DIR/openssl.cnf" 2>/dev/null

P12_PASS="$("$OPENSSL_BIN" rand -base64 24 | tr -d '\n')"
"$OPENSSL_BIN" pkcs12 -export -legacy \
  -inkey "$TMP_DIR/key.pem" -in "$TMP_DIR/cert.pem" -out "$TMP_DIR/identity.p12" \
  -passout "pass:$P12_PASS" -name "$CN" 2>/dev/null

KEYCHAIN_PASS="$("$OPENSSL_BIN" rand -base64 24 | tr -d '\n')"
security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
printf '%s' "$KEYCHAIN_PASS" > "$PASSWORD_FILE"
chmod 600 "$PASSWORD_FILE"
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"

# -T limits the imported key's ACL to the signing tools so builds never prompt.
security import "$TMP_DIR/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" \
  -T /usr/bin/codesign -T /usr/bin/security >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null

identity_exists || die "identity import failed; rerun the script"

log "Created identity: $CN"
log "Keychain: $KEYCHAIN (private key never leaves this Mac)"
log "Keychain password: $PASSWORD_FILE (0600, do not commit or share)"
log "Next: build with CODE_SIGNING_ALLOWED=NO, then run scripts/sign-app.sh <app path>"
