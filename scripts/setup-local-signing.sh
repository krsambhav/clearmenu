#!/bin/bash
set -euo pipefail
umask 077

identity_dir="${CLEARMENU_SIGNING_DIR:-$HOME/Library/Application Support/ClearMenu/Signing}"
keychain="$identity_dir/ClearMenu.keychain-db"
if [[ -s "$identity_dir/identity.sha1" && -e "$keychain" ]]; then
    printf 'ClearMenu signing identity already exists.\n'
    exit 0
fi
if [[ -e "$identity_dir" ]]; then
    printf 'Signing directory already exists. Check its contents before creating a new identity.\n' >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$identity_dir"
openssl rand -hex 32 > "$identity_dir/keychain-password"
password="$(cat "$identity_dir/keychain-password")"
export CLEARMENU_P12_PASSWORD="$(openssl rand -hex 32)"
cat > "$work/codesign.cnf" <<'CONFIG'
[req]
distinguished_name = subject
x509_extensions = signing
prompt = no
[subject]
CN = ClearMenu Local Code Signing
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
CONFIG
openssl req -new -x509 -newkey rsa:3072 -nodes -days 3650 -config "$work/codesign.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/openssl.log" || { cat "$work/openssl.log" >&2; exit 1; }
openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/identity.p12" -passout env:CLEARMENU_P12_PASSWORD \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/identity.p12" -k "$keychain" -P "$CLEARMENU_P12_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
openssl x509 -in "$work/cert.pem" -outform DER | shasum | awk '{print $1}' > "$identity_dir/identity.sha1"
security lock-keychain "$keychain"
printf 'Created a reusable local ClearMenu signing identity.\n'
