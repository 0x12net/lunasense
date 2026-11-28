#!/usr/bin/env bash
# Generates the test certificates in the given directory:
#   ca.pem         test CA
#   server.pem/key broker certificate for localhost and 127.0.0.1
#   client.pem/key client certificate (EC key)
#   other-ca.pem   a CA that signed nothing, to test a wrong CA
set -eu
dir=$1
mkdir -p "$dir"
cd "$dir"

ca_ext="-addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign"

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=lunasense test CA" \
    $ca_ext -keyout ca.key -out ca.pem 2>/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=other CA" \
    $ca_ext -keyout other-ca.key -out other-ca.pem 2>/dev/null

openssl req -newkey rsa:2048 -nodes -subj "/CN=localhost" \
    -keyout server.key -out server.csr 2>/dev/null
printf "subjectAltName=DNS:localhost,IP:127.0.0.1\n" > server.ext
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 \
    -extfile server.ext -out server.pem 2>/dev/null

openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=lunasense-client" \
    -keyout client.key -out client.csr 2>/dev/null
openssl x509 -req -in client.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 2 \
    -out client.pem 2>/dev/null

chmod 600 ./*.key
rm -f ./*.csr ./*.ext ./*.srl
