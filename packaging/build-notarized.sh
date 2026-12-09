#!/bin/bash
set -euo pipefail

: "${NETEMUL_CERTIFICATE:?Set the MACOS_DEVELOPER_ID_P12 secret}"
: "${NETEMUL_CERTIFICATE_PASSWORD:?Set the MACOS_DEVELOPER_ID_PASSWORD secret}"
: "${NETEMUL_NOTARY_KEY:?Set the MACOS_NOTARY_KEY secret}"
: "${NETEMUL_NOTARY_KEY_ID:?Set the MACOS_NOTARY_KEY_ID secret}"
: "${NETEMUL_NOTARY_ISSUER:?Set the MACOS_NOTARY_ISSUER secret}"

umask 077
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/netemul-sign.XXXXXXXX")"
keychain="$scratch/netemul.keychain-db"
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf -- "$scratch"
}
trap cleanup EXIT

printf '%s' "$NETEMUL_CERTIFICATE" | base64 -D > "$scratch/certificate.p12"
printf '%s\n' "$NETEMUL_NOTARY_KEY" > "$scratch/AuthKey.p8"
keychain_password="$(openssl rand -hex 24)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$scratch/certificate.p12" -k "$keychain" -P "$NETEMUL_CERTIFICATE_PASSWORD" \
    -T /usr/bin/codesign -T /usr/bin/security
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
identity="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application:/{print $2; exit}')"
if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    printf '%s\n' 'No valid Developer ID Application certificate with a private key was found.' >&2
    exit 1
fi

profile=netemul-notary
xcrun notarytool store-credentials "$profile" --keychain "$keychain" --key "$scratch/AuthKey.p8" \
    --key-id "$NETEMUL_NOTARY_KEY_ID" --issuer "$NETEMUL_NOTARY_ISSUER"
unset NETEMUL_CERTIFICATE NETEMUL_CERTIFICATE_PASSWORD NETEMUL_NOTARY_KEY NETEMUL_NOTARY_KEY_ID NETEMUL_NOTARY_ISSUER
NETEMUL_SIGN_IDENTITY="$identity" NETEMUL_SIGN_KEYCHAIN="$keychain" NETEMUL_NOTARY_PROFILE="$profile" \
    bash "$root/build-macos.sh" "$@"
