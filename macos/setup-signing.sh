#!/bin/bash
# 创建本机固定代码签名身份，使 App 更新后完全磁盘访问权限不失效
set -e

NAME="Altare AFK Developer"
# 本地自签名证书的临时口令，仅用于本机 import，非任何线上凭据
P12_PASS="local-dev-only"
TMP="$(mktemp -d)"
cd "$TMP"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$NAME"; then
  echo "已存在签名身份: $NAME"
  exit 0
fi

cat > cert.cnf <<'EOF'
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=Altare AFK Developer
[v3]
keyUsage=critical,digitalSignature
extendedKeyUsage=codeSigning
basicConstraints=critical,CA:FALSE
EOF

openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem \
  -days 3650 -nodes -config cert.cnf >/dev/null 2>&1
openssl pkcs12 -export -out cert.p12 -inkey key.pem -in cert.pem \
  -passout pass:"$P12_PASS" >/dev/null 2>&1

security import cert.p12 -k "$HOME/Library/Keychains/login.keychain-db" \
  -P "$P12_PASS" -T /usr/bin/codesign >/dev/null 2>&1
security add-trusted-cert -d -r trustRoot \
  -k "$HOME/Library/Keychains/login.keychain-db" cert.pem >/dev/null 2>&1 || true

rm -rf "$TMP"
echo "已创建并信任签名身份: $NAME"
