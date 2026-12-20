#!/bin/sh
# Makes a certificate for signing code, for this Mac only, and puts it into the login keychain.
set -eu
name=$1
if security find-certificate -c "$name" >/dev/null 2>&1; then
    echo "\"$name\" is there already."
    exit 0
fi
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
cat > "$folder/request" <<END
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = $name
[use]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
END
password=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$folder/request" -keyout "$folder/key" -out "$folder/certificate" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$folder/key" -in "$folder/certificate" -name "$name" -passout "pass:$password" -out "$folder/identity.p12"
security import "$folder/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$password" -T /usr/bin/codesign
echo "Made \"$name\". The first build asks for the keychain password: choose Always Allow."
