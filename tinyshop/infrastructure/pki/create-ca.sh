#!/usr/bin/env bash
# Creates TinyShop's root CA (if it doesn't exist yet) and the issuing intermediate (TS-029).
# Usage: read -rs TINYSHOP_ROOT_PASS; export TINYSHOP_ROOT_PASS; ./create-ca.sh
#
# Where things go (override both for a throwaway PKI, as CI does):
#   TINYSHOP_ROOT_DIR  the root's key, certificate and records   (default ~/.tinyshop-pki/root)
#   TINYSHOP_PKI_OUT   the intermediate, leaves, root.crt copy   (default pki/out, git-ignored)
set -euo pipefail
# New files (keys!) readable by their owner only. (Not enforced on Windows; see the notes.)
umask 077

PKI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${TINYSHOP_PKI_OUT:-$PKI/out}"
ROOT_DIR="${TINYSHOP_ROOT_DIR:-$HOME/.tinyshop-pki/root}"
# The passphrase only ever comes from the environment: never an argument (history, ps).
: "${TINYSHOP_ROOT_PASS:?set it first: read -rs TINYSHOP_ROOT_PASS; export TINYSHOP_ROOT_PASS}"

# --- The root (only if it doesn't exist yet) ---
if [[ -f "$ROOT_DIR/root.crt" ]]; then
  echo "Using the existing root in $ROOT_DIR"
else
  echo "Creating the root in $ROOT_DIR"
  mkdir -p "$ROOT_DIR/db/certs"
  # The root's records, for when it signs intermediates (root.cnf's [root_ca]).
  touch "$ROOT_DIR/db/index.txt"
  openssl rand -hex 16 > "$ROOT_DIR/db/serial"
  # P-384, encrypted with the passphrase.
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -aes256 \
    -pass env:TINYSHOP_ROOT_PASS -out "$ROOT_DIR/root.key"
  # Self-signed, 10 years. root.cnf supplies the name, the extensions and SHA-384;
  # "req" can't read the lifetime from a config, so -days stays here.
  openssl req -x509 -new -key "$ROOT_DIR/root.key" -passin env:TINYSHOP_ROOT_PASS \
    -config "$PKI/root.cnf" -days 3650 -out "$ROOT_DIR/root.crt"
fi

# --- The intermediate (never overwritten) ---
# A new intermediate key would orphan every leaf the old one signed, so stop instead.
if [[ -f "$OUT/intermediate/intermediate.crt" ]]; then
  echo "An intermediate already exists in $OUT/intermediate; not overwriting it." >&2
  exit 1
fi
echo "Creating the intermediate in $OUT/intermediate"
mkdir -p "$OUT/intermediate/db/certs"
# Its records, for when it signs leaves (intermediate.cnf's [issuing_ca]).
touch "$OUT/intermediate/db/index.txt"
openssl rand -hex 16 > "$OUT/intermediate/db/serial"
echo 01 > "$OUT/intermediate/db/crlnumber"

# The intermediate's side: its own P-384 key (not encrypted: it signs unattended) and a CSR.
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384 -out "$OUT/intermediate/intermediate.key"
openssl req -new -key "$OUT/intermediate/intermediate.key" -config "$PKI/intermediate.cnf" \
  -out "$OUT/intermediate/intermediate.csr"

# The root's side: sign it. root.cnf's paths are relative (dir = .), so run from $ROOT_DIR.
# -batch: don't ask "Sign the certificate? [y/n]". The root decides what the intermediate
# may do: [intermediate_ext] (pathlen:0, EKU, name constraints), 2 years.
(cd "$ROOT_DIR" && openssl ca -batch -config "$PKI/root.cnf" -extensions intermediate_ext \
  -passin env:TINYSHOP_ROOT_PASS \
  -in "$OUT/intermediate/intermediate.csr" -out "$OUT/intermediate/intermediate.crt")

# The root's certificate (public) next to everything else, for verifying. Never its key.
cp "$ROOT_DIR/root.crt" "$OUT/root.crt"
chmod 644 "$OUT/root.crt" "$OUT/intermediate/intermediate.crt"

echo "Done: $OUT/root.crt, $OUT/intermediate/intermediate.crt"
