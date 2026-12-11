#!/bin/bash
# Creates a self-signed code-signing identity "Siri Remote Voice Local" in your login keychain.
# Why: with ad-hoc signing every rebuild looks like a new app to macOS, so Accessibility and
# Input Monitoring have to be granted again. A stable local identity keeps those grants.
# No Apple Developer account needed. Run once, as yourself (it may ask for your login password
# to let codesign use the key).
set -euo pipefail
NAME="Siri Remote Voice Local"
if security find-identity -p codesigning | grep -q "$NAME"; then
    echo "✅ 已经有签名身份「${NAME}」"; exit 0
fi
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
cat > "$DIR/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/cert.cnf" \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
PASS="$(openssl rand -hex 16)"
openssl pkcs12 -export -legacy -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
    -out "$DIR/id.p12" -passout "pass:$PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
    -out "$DIR/id.p12" -passout "pass:$PASS"
security import "$DIR/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" \
    -T /usr/bin/codesign
echo "✅ 已创建签名身份「${NAME}」。之后 ./build.sh 和 ./install.sh 会自动用它签名。"
