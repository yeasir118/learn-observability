#!/usr/bin/env bash
# Proves the PKI accepts what it should and rejects what it shouldn't (TS-029, AC2).
# The positive and negative tests of phase 4, as a permanent check. CI runs it on every push.
# Usage: ./verify-all.sh   (after create-ca.sh and issue-all.sh; honours TINYSHOP_PKI_OUT)
# Prints PASS/FAIL per test; exits 1 if any test failed.
set -euo pipefail
PKI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${TINYSHOP_PKI_OUT:-$PKI/out}"
ROOT="$OUT/root.crt" INT="$OUT/intermediate/intermediate.crt" L="$OUT/leaves"
# Scratch space for the attacker's certificates, deleted however the script ends.
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
# If a setup step fails (set -e stops the script), say where, instead of stopping silently.
trap 'echo "verify-all.sh: a setup step failed at line $LINENO" >&2' ERR
FAILED=0

# expect_ok <description> <openssl verify arguments...>
expect_ok() {
  local what=$1; shift
  if openssl verify "$@" >/dev/null 2>&1; then echo "PASS  $what"
  else echo "FAIL  $what (expected OK)"; FAILED=1; fi
}

# expect_error <code> <description> <openssl verify arguments...>
# Checks the EXACT error code: failing for the wrong reason (a typo in a path) is a FAIL.
# The output is captured first: with pipefail, "openssl verify | grep" would take
# openssl's own (expected) failure as the pipeline's result.
expect_error() {
  local code=$1 what=$2 output; shift 2
  output=$(openssl verify "$@" 2>&1 || true)
  if grep -q "^error $code " <<< "$output"; then echo "PASS  $what (error $code)"
  else
    echo "FAIL  $what (expected error $code). openssl said:"
    while IFS= read -r line; do echo "      $line"; done <<< "$output"
    FAILED=1
  fi
}

# new_csr <name> <CN> <SAN>: an attacker-side key and CSR in $TMP (leaf.cnf reads LEAF_CN/LEAF_SAN).
new_csr() {
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$TMP/$1.key" 2>/dev/null
  LEAF_CN=$2 LEAF_SAN=$3 openssl req -new -key "$TMP/$1.key" -config "$PKI/leaf.cnf" -out "$TMP/$1.csr"
}

for f in "$ROOT" "$INT" "$L/gateway/gateway.crt"; do
  [[ -f "$f" ]] || { echo "Missing $f: run create-ca.sh and issue-all.sh first." >&2; exit 2; }
done

R=(-CAfile "$ROOT" -untrusted "$INT")
GW="$L/gateway/gateway.crt"

echo "== What must pass"
# 1. Every issued leaf verifies for its own name, through the intermediate.
for crt in "$L"/*/*.crt; do
  [[ $crt == *.chain.crt ]] && continue
  c=$(basename "$crt" .crt)
  expect_ok "$c verifies as $c.tinyshop.internal" "${R[@]}" -verify_hostname "$c.tinyshop.internal" "$crt"
done
expect_ok "frontend verifies as localhost" "${R[@]}" -verify_hostname localhost "$L/frontend/frontend.crt"
expect_ok "frontend verifies as 127.0.0.1" "${R[@]}" -verify_ip 127.0.0.1 "$L/frontend/frontend.crt"
expect_ok "gateway's chain file is enough"  -CAfile "$ROOT" -untrusted "$L/gateway/gateway.chain.crt" "$GW"
expect_ok "gateway (server-client) may act as a client" "${R[@]}" -purpose sslclient "$GW"

echo "== What must be rejected"
# 2. The server forgot the intermediate: no path to the root.
expect_error 20 "no intermediate sent" -CAfile "$ROOT" "$GW"

# 3. A genuine certificate, for someone else.
expect_error 62 "gateway's certificate used as payment-service" "${R[@]}" -verify_hostname payment-service.tinyshop.internal "$GW"
expect_error 64 "frontend's certificate for a foreign IP" "${R[@]}" -verify_ip 10.0.0.5 "$L/frontend/frontend.crt"

# 4. A name outside the name constraints, really signed by our intermediate (as a thief of its
#    key would). "openssl x509 -req", not "openssl ca": a test must not add to the real index.txt.
new_csr example www.example.com DNS:www.example.com
openssl x509 -req -in "$TMP/example.csr" -CA "$INT" -CAkey "$OUT/intermediate/intermediate.key" \
  -days 1 -copy_extensions copy -out "$TMP/example.crt" 2>/dev/null
expect_error 47 "www.example.com, signed by our intermediate" "${R[@]}" "$TMP/example.crt"

# 5. Past its lifetime: pretend it's 31 days from now.
expect_error 10 "gateway, 31 days from now" "${R[@]}" -attime $(( $(date +%s) + 31 * 86400 )) "$GW"

# 6. Someone else's root, with OUR root's name, issues gateway.tinyshop.internal.
# (A config file, not -subj "/O=...": Git Bash would turn that into a Windows path.)
printf '[req]\nprompt = no\ndistinguished_name = dn\n[dn]\nO = TinyShop\nCN = TinyShop Root CA\n' > "$TMP/evil-root.cnf"
openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -noenc -days 1 -config "$TMP/evil-root.cnf" \
  -keyout "$TMP/evil-root.key" -out "$TMP/evil-root.crt" 2>/dev/null
new_csr fake-gateway gateway.tinyshop.internal DNS:gateway.tinyshop.internal
openssl x509 -req -in "$TMP/fake-gateway.csr" -CA "$TMP/evil-root.crt" -CAkey "$TMP/evil-root.key" \
  -days 1 -copy_extensions copy -out "$TMP/fake-gateway.crt" 2>/dev/null
expect_error 20 "a foreign root with our root's name" "${R[@]}" -verify_hostname gateway.tinyshop.internal "$TMP/fake-gateway.crt"

# 7. A rogue CA made below our intermediate with its key: pathlen stops it.
printf '[rogue_ext]\nbasicConstraints = critical, CA:TRUE\nkeyUsage = critical, keyCertSign, cRLSign\n' > "$TMP/rogue.cnf"
new_csr rogue rogue.tinyshop.internal DNS:rogue.tinyshop.internal
openssl x509 -req -in "$TMP/rogue.csr" -CA "$INT" -CAkey "$OUT/intermediate/intermediate.key" \
  -days 1 -extfile "$TMP/rogue.cnf" -extensions rogue_ext -out "$TMP/rogue.crt" 2>/dev/null
new_csr rogue-gateway gateway.tinyshop.internal DNS:gateway.tinyshop.internal
openssl x509 -req -in "$TMP/rogue-gateway.csr" -CA "$TMP/rogue.crt" -CAkey "$TMP/rogue.key" \
  -days 1 -copy_extensions copy -out "$TMP/rogue-gateway.crt" 2>/dev/null
cat "$TMP/rogue.crt" "$INT" > "$TMP/rogue-chain.crt"
expect_error 25 "a rogue CA below the intermediate" -CAfile "$ROOT" -untrusted "$TMP/rogue-chain.crt" "$TMP/rogue-gateway.crt"

# 8. The server profile may not act as a client (EKU serverAuth only).
expect_error 26 "payment-service (server) as a client" "${R[@]}" -purpose sslclient "$L/payment-service/payment-service.crt"

# 9. The root's own name constraints: an intermediate WITHOUT constraints, signed with the root's
#    key (as a thief of that key would), issues www.example.com. Needs the root's key and
#    passphrase, so it runs in CI and wherever TINYSHOP_ROOT_PASS is set; otherwise it's skipped.
ROOT_KEY="${TINYSHOP_ROOT_DIR:-$HOME/.tinyshop-pki/root}/root.key"
if [[ -n "${TINYSHOP_ROOT_PASS:-}" && -f "$ROOT_KEY" ]]; then
  printf '[ext]\nbasicConstraints = critical, CA:TRUE, pathlen:0\nkeyUsage = critical, keyCertSign, cRLSign\n' > "$TMP/free-int.cnf"
  new_csr free-int "Unconstrained Issuing CA" DNS:free-int.tinyshop.internal
  openssl x509 -req -in "$TMP/free-int.csr" -CA "$ROOT" -CAkey "$ROOT_KEY" -passin env:TINYSHOP_ROOT_PASS \
    -days 1 -extfile "$TMP/free-int.cnf" -extensions ext -out "$TMP/free-int.crt" 2>/dev/null
  new_csr free-example www.example.com DNS:www.example.com
  openssl x509 -req -in "$TMP/free-example.csr" -CA "$TMP/free-int.crt" -CAkey "$TMP/free-int.key" \
    -days 1 -copy_extensions copy -out "$TMP/free-example.crt" 2>/dev/null
  expect_error 47 "www.example.com under an unconstrained intermediate (the root's own constraints)" \
    -CAfile "$ROOT" -untrusted "$TMP/free-int.crt" "$TMP/free-example.crt"
else
  echo "SKIP  the root's own name constraints (needs TINYSHOP_ROOT_PASS and the root's key)"
fi

if [[ $FAILED -eq 0 ]]; then echo "All tests passed."; else echo "Some tests FAILED." >&2; fi
exit $FAILED
