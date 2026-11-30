#!/bin/bash
# Decrypt a volume_key escrow packet produced by fedora45.ks's
# --escrowcert/--backuppassphrase handling and print the secret it
# contains (a LUKS passphrase) to stdout.
#
# The escrow packet is a volume_key packet, CMS-encrypted to a
# certificate's public key. Decrypting it requires the matching private
# key in an NSS database alongside its certificate (volume_key looks the
# key up via the cert, not just the raw key), so this builds a throwaway
# NSS database from the given key/cert pair, runs `volume_key --secrets`
# against it, and shreds the database afterward.
set -eu

usage() {
  echo "usage: $0 <escrow-file> <private-key-file> [cert-file]" >&2
  exit 1
}

ESCROW_FILE=${1:?$(usage)}
KEY_FILE=${2:?$(usage)}
CERT_FILE=${3:-${KEY_FILE%.key}.crt}

for f in "$ESCROW_FILE" "$KEY_FILE" "$CERT_FILE"; do
  if [ ! -r "$f" ]; then
    echo "error: cannot read $f" >&2
    exit 1
  fi
done

WORKDIR=$(mktemp -d)
cleanup() {
  shred -u "$WORKDIR"/*.p12 2>/dev/null || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

openssl pkcs12 -export \
  -inkey "$KEY_FILE" -in "$CERT_FILE" -name escrow \
  -out "$WORKDIR/bundle.p12" -passout pass: >/dev/null

mkdir "$WORKDIR/nssdb"
certutil -N -d "sql:$WORKDIR/nssdb" --empty-password
pk12util -i "$WORKDIR/bundle.p12" -d "sql:$WORKDIR/nssdb" -W '' >/dev/null

SECRETS=$(volume_key --secrets -d "sql:$WORKDIR/nssdb" "$ESCROW_FILE")

PASSPHRASE=$(printf '%s\n' "$SECRETS" | sed -n 's/^Passphrase:\t//p')
if [ -z "$PASSPHRASE" ]; then
  echo "error: packet did not contain a passphrase secret" >&2
  echo "$SECRETS" >&2
  exit 1
fi

printf '%s\n' "$PASSPHRASE"
