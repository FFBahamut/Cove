#!/usr/bin/env bash
# Creates a self-signed code-signing identity, "Cove Local Signing", in your
# login keychain. build_app.sh picks it up automatically.
#
# Why: an ad-hoc signature changes with every build, and macOS ties the
# Screen Recording grant to the signature, so each rebuild loses the grant
# (System Settings may still show Cove switched on, for the old build). With
# a stable identity the grant survives rebuilds.
#
#   ./Tools/make_signing_identity.sh
#
# macOS asks for your login password once (to trust the certificate for code
# signing), and the first build may ask to let codesign use the key: choose
# "Always Allow". The certificate only works on this Mac and can't notarise
# or distribute apps. Remove it any time in Keychain Access (login keychain,
# My Certificates, "Cove Local Signing").
set -euo pipefail

NAME="Cove Local Signing"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
# Apple's LibreSSL: its PKCS#12 defaults are ones the keychain can import
# (a Homebrew OpenSSL 3 earlier in PATH would need -legacy).
OPENSSL=/usr/bin/openssl

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: run this on macOS" >&2
    exit 1
fi

# Listings are captured before grep: with pipefail, `security | grep -q` can
# fail on SIGPIPE when grep stops reading early.
has_identity() {
    local listing
    listing="$(security find-identity "$@" -p codesigning "${KEYCHAIN}" 2>/dev/null || true)"
    grep -q "\"${NAME}\"" <<<"${listing}"
}

if has_identity -v; then
    echo "\"${NAME}\" already exists. Nothing to do."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

cat > "${WORK}/cert.conf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = ${NAME}
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

echo "==> Creating the certificate (valid 10 years)"
"${OPENSSL}" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "${WORK}/cert.conf" -keyout "${WORK}/key.pem" -out "${WORK}/cert.pem" 2>/dev/null

# Temporary password for the hand-over file only; it's deleted on exit. The
# file name becomes the key's label in the keychain (and in codesign's
# "wants to access key" prompt), hence the identity's name.
PASSWORD="cove-$(date +%s)-${RANDOM}"
"${OPENSSL}" pkcs12 -export -name "${NAME}" -inkey "${WORK}/key.pem" -in "${WORK}/cert.pem" \
    -out "${WORK}/${NAME}.p12" -passout "pass:${PASSWORD}"

echo "==> Importing into the login keychain"
security import "${WORK}/${NAME}.p12" -k "${KEYCHAIN}" -P "${PASSWORD}" -T /usr/bin/codesign >/dev/null

echo "==> Trusting it for code signing (macOS asks for your password)"
security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${WORK}/cert.pem"

if has_identity -v; then
    echo "==> Done: \"${NAME}\" is ready. Now:"
    echo "    ./build_app.sh"
    echo "    tccutil reset ScreenCapture com.cove.app   # once, to drop grants for the old ad-hoc builds"
    echo "    open dist/Cove.app                         # then grant Screen Recording one last time"
else
    echo "warning: the identity was imported but isn't listed as valid for code signing." >&2
    echo "         Open Keychain Access, find \"${NAME}\", and set Trust > Code Signing to Always Trust." >&2
    exit 1
fi
