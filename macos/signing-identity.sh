#!/bin/sh
# Prints the common name of the local self-signed certificate used to sign the app,
# creating it on first use. find-identity reports it as invalid (it is not issued by
# Apple), so codesign is pointed at it by name rather than at an identity hash.
#
# A fixed signing identity keeps the app's keychain access stable: with ad-hoc
# signatures every rebuild looks like a different program and macOS asks for the
# login password again.
#
# Environment: SIGNING_IDENTITY overrides the name; SKIP_SIGNING=1 disables signing.
set -eu
cd "$(dirname "$0")"

IDENTITY="${SIGNING_IDENTITY:-APIBalancePet Local Signing}"
if [ "${SKIP_SIGNING:-0}" = "1" ]; then
  echo "-"
  exit 0
fi

if security find-identity -v -p codesigning | grep -q "\"$IDENTITY\""; then
  echo "$IDENTITY"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
prompt = no
x509_extensions = ext
[ dn ]
CN = $IDENTITY
O = APIBalancePet
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
  -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/openssl.cnf" >/dev/null 2>&1
# macOS reads PBES2 PKCS#12 files unreliably; export with the legacy algorithms.
openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$work/cert.pem" \
  -name "$IDENTITY" -passout pass:apibalancepet -out "$work/identity.p12" >/dev/null 2>&1

keychain="$HOME/Library/Keychains/login.keychain-db"
if ! security import "$work/identity.p12" -k "$keychain" -P apibalancepet -T /usr/bin/codesign >/dev/null 2>&1; then
  echo "could not add the signing certificate to the login keychain" >&2
  echo "-"
  exit 0
fi
# Trusted only for local code signing; the identity shows up as valid for codesign.
security add-trusted-cert -d -r trustRoot -p codeSign -k "$keychain" "$work/cert.pem" >/dev/null 2>&1 || true

echo "$IDENTITY"
