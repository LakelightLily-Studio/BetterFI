#!/bin/zsh
set -eu

# 创建仅供本机 BetterGI Mac 开发构建使用的固定签名身份。
# 私钥保存在独立钥匙串中；仓库只保存脚本，不保存密码或私钥。
identity="BetterGI Local Development"
signing_root="$HOME/Library/Application Support/BetterGI Mac Signing"
keychain="$HOME/Library/Keychains/BetterGI-Mac-Signing.keychain-db"
password_file="$signing_root/keychain-password"
certificate="$signing_root/cert.pem"
umask 077
mkdir -p "$signing_root"

if [[ ! -f "$password_file" ]]; then
    openssl rand -hex 32 > "$password_file"
fi
password=$(<"$password_file")

if [[ ! -f "$keychain" ]]; then
    security create-keychain -p "$password" "$keychain"
fi
security unlock-keychain -p "$password" "$keychain"

if ! security find-identity -v -p codesigning "$keychain" | grep -Fq "$identity"; then
    work=$(mktemp -d "$signing_root/.cert.XXXXXXXX")
    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$work/key.pem" -out "$certificate" -days 3650 \
        -subj "/CN=$identity" \
        -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1
    openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$certificate" \
        -out "$work/identity.p12" -passout pass:bettergi-local >/dev/null 2>&1
    security import "$work/identity.p12" -k "$keychain" -P bettergi-local \
        -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: \
        -s -k "$password" "$keychain" >/dev/null
    security add-trusted-cert -r trustRoot -k "$keychain" "$certificate"
fi

# 让 codesign 能在钥匙串搜索列表中找到这个身份，同时保留用户已有的钥匙串。
existing=()
while IFS= read -r item; do
    item=$(printf '%s' "$item" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')
    [[ -z "$item" || "$item" == "$keychain" ]] && continue
    existing+=("$item")
done < <(security list-keychains -d user)
existing+=("$keychain")
security list-keychains -d user -s "${existing[@]}"

security find-identity -v -p codesigning "$keychain"
printf '签名身份已就绪：%s\n' "$identity"
