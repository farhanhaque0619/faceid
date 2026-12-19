#!/bin/bash
# Makes the two keys a release needs, once, outside the project:
#
#   signing.keychain-db   a self-signed code-signing certificate in its own
#                         keychain. Every build signed with it counts as the same
#                         app, so macOS keeps Glance's permissions across updates.
#   update-key            signs the update file. Glance installs nothing without it.
#
# Lose them and existing copies can't be updated any more; leak them and someone
# else could sign an update. Back the folder up somewhere private.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEYS="${GLANCE_KEYS:-$HOME/Library/Application Support/Glance Release Keys}"
KEYCHAIN="$KEYS/signing.keychain-db"
[[ "$KEYS" != "$ROOT"* ]] || { echo "Keep the keys out of the project folder." >&2; exit 1; }
umask 077
mkdir -p "$KEYS"
chmod 700 "$KEYS"

if [[ ! -f "$KEYCHAIN" ]]; then
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  openssl rand -hex 24 > "$KEYS/signing-password"
  password="$(cat "$KEYS/signing-password")"
  cat > "$WORK/cert.conf" <<'CONF'
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = Glance Self-Signed
[usage]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
  /usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -days 7300 -nodes -config "$WORK/cert.conf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/identity.p12" -passout "file:$KEYS/signing-password"
  # Commands go in on standard input, so the password never shows up in a process list.
  /usr/bin/security -i > /dev/null <<COMMANDS
create-keychain -p $password "$KEYCHAIN"
set-keychain-settings "$KEYCHAIN"
unlock-keychain -p $password "$KEYCHAIN"
import "$WORK/identity.p12" -k "$KEYCHAIN" -P $password -T /usr/bin/codesign
set-key-partition-list -S apple-tool:,apple:,codesign: -s -k $password "$KEYCHAIN"
COMMANDS
  echo "Made a signing certificate in $KEYCHAIN"
fi
if [[ ! -f "$KEYS/update-key" ]]; then
  "$ROOT/scripts/sign-update.sh" make-key "$KEYS/update-key"
fi
echo "Public update key: $("$ROOT/scripts/sign-update.sh" public-key "$KEYS/update-key")"
