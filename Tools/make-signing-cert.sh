#!/bin/zsh
# One-time: creates a self-signed code-signing certificate in its OWN keychain (~/Library/Keychains/powerwidget-signing.keychain-db).
# Your login keychain and the keychain search list are not touched. build.sh signs with it, so macOS permissions
# (Accessibility) survive rebuilds: they are tied to this certificate instead of to each build's hash.
set -e
NAME="PowerWidget Local Signing"
KC=~/Library/Keychains/powerwidget-signing.keychain-db
if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then echo "already exists: $KC"; exit 0; fi
[ -e "$KC" ] && security delete-keychain "$KC"          # leftover from an interrupted run
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > $TMP/openssl.cnf <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config $TMP/openssl.cnf -keyout $TMP/key.pem -out $TMP/cert.pem 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey $TMP/key.pem -in $TMP/cert.pem -out $TMP/id.p12 -passout pass:pw 2>/dev/null
security create-keychain -p "" "$KC"
security set-keychain-settings "$KC"                      # no auto-lock timeout
security unlock-keychain -p "" "$KC"
security import $TMP/id.p12 -k "$KC" -P pw -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "" "$KC" >/dev/null
echo "created: $KC"
