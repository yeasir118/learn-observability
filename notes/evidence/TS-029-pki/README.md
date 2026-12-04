# TS-029: a snapshot of TinyShop's private PKI

The public half of the PKI (Public Key Infrastructure) built by hand in TS-029 phases 1–4, frozen on 2026-12-05. The notes are in [m1_5.md](../../m1_5.md#ts-029-a-private-pki-by-hand).

**This is the first root, without name constraints of its own.** In phase 6 (question 4), the root was recreated with the same name constraints as the intermediate, and everything below it was reissued. The live PKI no longer matches these files; they stay as the record of phases 1–4.

**No private keys are here.** The live PKI is in `tinyshop/infrastructure/pki/out/` (git-ignored) and the root's key is in `~/.tinyshop-pki/root/`, outside the repository. Everything here is public by nature: a server hands its certificate to anyone who connects.

Every `.crt` has a `.txt` next to it: the same certificate in readable form (`openssl x509 -noout -text`).

## Files
| File | What it is |
|---|---|
| `root.crt` | TinyShop Root CA: P-384, 10 years, `pathlen:1` |
| `intermediate.crt`, `intermediate.csr` | TinyShop Issuing CA (`pathlen:0`, name-constrained), and the request the root signed |
| `root-index.txt` | the root's records (`openssl ca`'s `index.txt`): one line, the intermediate |
| `intermediate-index.txt` | the intermediate's records: five leaves, two of them revoked (`R`) |
| `crl.pem`, `crl.txt` | the intermediate's CRL (Certificate Revocation List), number 01, valid until 2026-12-11 |
| `leaves/` | gateway, payment-service, frontend: certificate, CSR and chain file (certificate + intermediate, what a server sends) |
| `negative/example.crt` | test 4: `www.example.com`, really signed by our intermediate; rejected by the name constraints |
| `negative/evil-root.crt`, `fake-gateway.crt` | test 6: an attacker's root with **our root's name**, and the gateway certificate it issued |
| `negative/rogue-ca.crt`, `rogue-gateway.crt` | test 7: a CA made below our intermediate with its key, and a leaf it issued |
| `negative/payment-service-revoked.crt` | test 8: the first payment-service certificate, revoked (superseded) |

## Re-running the tests
These certificates expire (the leaves on 2027-01-01) and the CRL goes stale on 2026-12-11, so pin the date with `-attime`. From this folder, in Git Bash:
```bash
AT="-attime $(date -d 2026-12-06 +%s)"
R="-CAfile root.crt -untrusted intermediate.crt $AT"

# 1. The real leaves: OK
for C in gateway payment-service frontend; do openssl verify $R -verify_hostname $C.tinyshop.internal leaves/$C.crt; done
# 2. No intermediate: error 20. With the chain file: OK
openssl verify -CAfile root.crt $AT leaves/gateway.crt
openssl verify -CAfile root.crt -untrusted leaves/gateway.chain.crt $AT leaves/gateway.crt
# 3. The wrong name / IP: errors 62 and 64
openssl verify $R -verify_hostname payment-service.tinyshop.internal leaves/gateway.crt
openssl verify $R -verify_ip 10.0.0.5 leaves/frontend.crt
# 4. Outside the name constraints: error 47
openssl verify $R negative/example.crt
# 5. 31+ days later: error 10
openssl verify -CAfile root.crt -untrusted intermediate.crt -attime $(date -d 2027-01-05 +%s) leaves/gateway.crt
# 6. A foreign root with our root's name: error 20
openssl verify $R -verify_hostname gateway.tinyshop.internal negative/fake-gateway.crt
# 7. A rogue CA below the intermediate: error 25
cat negative/rogue-ca.crt intermediate.crt > rogue-chain.tmp
openssl verify -CAfile root.crt -untrusted rogue-chain.tmp $AT negative/rogue-gateway.crt; rm rogue-chain.tmp
# 8. Revoked: error 23 with -crl_check; the new payment-service certificate: OK
openssl verify $R -crl_check -CRLfile crl.pem negative/payment-service-revoked.crt
openssl verify $R -crl_check -CRLfile crl.pem leaves/payment-service.crt
```

## How it was made
- **Phases 1–4:** the commands are in the notes, under each phase's "Commands".
- **This snapshot:** a copy of the public files (`.crt`, `.csr`, `index.txt`, `crl.pem`) from `pki/out/` and the root's `db/`, plus a `.txt` dump of each:
  ```bash
  for f in $(find . -name '*.crt' ! -name '*.chain.crt'); do openssl x509 -in $f -noout -text > ${f%.crt}.txt; done
  openssl crl -in crl.pem -noout -text > crl.txt
  ```
- **Checked before committing:** no `.key` files, and no file contains "PRIVATE KEY".
