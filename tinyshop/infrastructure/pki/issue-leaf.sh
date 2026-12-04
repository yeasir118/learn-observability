#!/usr/bin/env bash
# Issues a leaf certificate for one TinyShop component (TS-029), valid 30 days.
# Usage: ./issue-leaf.sh <component> <server|server-client> <SAN list>
#   ./issue-leaf.sh gateway server-client "DNS:gateway.tinyshop.internal"
#   ./issue-leaf.sh frontend server-client "DNS:frontend.tinyshop.internal,DNS:localhost,IP:127.0.0.1,IP:::1"
# Writes <out>/leaves/<component>/: <component>.key, .csr, .crt and .chain.crt (what a server sends).
# Each run makes a new key: short-lived certificates, fresh keys.
set -euo pipefail
umask 077

PKI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${TINYSHOP_PKI_OUT:-$PKI/out}"

[[ $# -eq 3 ]] || { echo "Usage: $0 <component> <server|server-client> <SAN list>" >&2; exit 2; }
COMPONENT=$1 PROFILE=$2 SAN=$3

# The profile name maps to an extensions section in intermediate.cnf.
case "$PROFILE" in
  server)        EXT=server_ext ;;
  server-client) EXT=server_client_ext ;;
  *) echo "Unknown profile: $PROFILE (server or server-client)" >&2; exit 2 ;;
esac

[[ -f "$OUT/intermediate/intermediate.crt" ]] || {
  echo "No intermediate in $OUT/intermediate: run create-ca.sh first." >&2; exit 1; }

DIR="$OUT/leaves/$COMPONENT"

# The component's side: a new key and a CSR. The key never leaves $DIR.
make_key_and_csr() {
  mkdir -p "$DIR"
  # leaf.cnf reads these ($ENV::LEAF_CN, $ENV::LEAF_SAN): no -subj, which Git Bash mangles.
  export LEAF_CN="$COMPONENT.tinyshop.internal" LEAF_SAN="$SAN"
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$DIR/$COMPONENT.key"
  openssl req -new -key "$DIR/$COMPONENT.key" -config "$PKI/leaf.cnf" -out "$DIR/$COMPONENT.csr"
}

# The CA's side: the intermediate signs the CSR with the chosen profile.
# It sees only the CSR (names and public key), never the private key.
sign_csr() {
  # intermediate.cnf's paths are relative (dir = .), so run from the intermediate's folder.
  (cd "$OUT/intermediate" && openssl ca -batch -notext -config "$PKI/intermediate.cnf" \
    -extensions "$EXT" -in "$DIR/$COMPONENT.csr" -out "$DIR/$COMPONENT.crt")
  # What a server sends: its certificate, then the intermediate (never the root).
  cat "$DIR/$COMPONENT.crt" "$OUT/intermediate/intermediate.crt" > "$DIR/$COMPONENT.chain.crt"
  chmod 644 "$DIR/$COMPONENT.crt" "$DIR/$COMPONENT.chain.crt"
}

make_key_and_csr
sign_csr
echo "Issued $DIR/$COMPONENT.crt ($PROFILE, $SAN)"
