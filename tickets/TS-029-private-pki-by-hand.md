---
key: TS-029
title: A private PKI by hand (OpenSSL)
type: Task
status: Done
priority: High
points: 8
assignee: yeasir118
reporter: claude
epic: TS-027
labels: [m1.5, pki, tls]
depends_on: [TS-028]
created: 2026-11-19
---

# TS-029: A private PKI by hand (OpenSSL)

## Summary
Become a certificate authority. With plain OpenSSL, create:
- TinyShop's offline root
- its name-constrained issuing intermediate
- scripts that issue a leaf certificate for any component, with each extension written out and explained

CI builds the same PKI from scratch for every run, and proves that it accepts what it should and rejects what it shouldn't.

## Background
- Epic TS-027, decisions:
  - D27: by hand first
  - D28: two tiers, ECDSA, lifetimes
  - D29: `tinyshop.internal`, name constraints
  - D30: narrow trust
  - D32: keys
  - D34: SPIFFE IDs, later
  - D39: `tls.md`
- TS-028 (`notes/m1_5.md`): the certificate fields, the chains of public websites, and the threat model this PKI answers.

```
TinyShop Root CA         ECDSA P-384, 10 years   key encrypted, outside the repository, used only to sign intermediates
  └── TinyShop Issuing CA  ECDSA P-384, 2 years    pathlen:0, name-constrained
        └── <component>.tinyshop.internal          ECDSA P-256, 30 days
```

## Decisions (refinement, 2026-11-28)
| # | Decision | Why |
|---|---|---|
| 1 | **The root's key lives outside the repository**, in `~/.tinyshop-pki/root/`, encrypted with a passphrase. It's never mounted into a container. | "Offline" in a lab: not in the repository, not reachable from Docker. |
| 2 | **Layout:** `tinyshop/infrastructure/pki/` holds the OpenSSL config files and the scripts (committed). Generated material (the intermediate, leaves, the CA database) goes in `pki/out/` (git-ignored). | The rules are code; the material isn't. |
| 3 | **The CA tool is `openssl ca`** (with its `index.txt` database and serial file), not `openssl x509 -req`. | It's the real CA tool: it records every certificate it issues (an inventory for free), enforces a naming policy, and supports revocation (shown once, D37). |
| 4 | **Lifetimes:** root 10 years, intermediate 2 years, leaves 30 days. | D28. |
| 5 | **Leaf profiles:** `server` (serverAuth) and `server-client` (serverAuth and clientAuth). | The second is needed for mutual TLS in TS-034. |
| 6 | **Name constraints** on the intermediate: DNS `tinyshop.internal` (and its subdomains), DNS `localhost`, IP `127.0.0.1` and `::1`, and **URI `tinyshop.internal`**. | TS-034's SPIFFE IDs (`spiffe://tinyshop.internal/<service>`) are URI SANs; constraining them now avoids reissuing the intermediate. |
| 7 | **Key and CSR are separate from signing:** one step plays the component (make a key and a CSR), another plays the CA (sign the CSR). | It shows that a private key never travels to the CA (question 2), which is how TS-035 works too. |
| 8 | **Bash scripts**, run the same way in Git Bash and on the Ubuntu CI runner. | One implementation. |
| 9 | **CI:** a new `pki` job, with no Docker: build a throwaway PKI (random passphrase), issue every leaf, and run the positive and negative checks. `ci-passed` needs it. | Fast, and AC2 becomes a permanent test. |
| 10 | **`tinyshop/docs/tls.md` starts here:** the threat model (moved from TS-028's notes), the PKI, and the certificate inventory. | D39. |
| 11 | **The root is name-constrained too** (phase 6, question 4), with the same list as the intermediate; the intermediate keeps its own copy. | The root goes into the Windows trust store (TS-030). Chrome, Edge, Firefox and OpenSSL apply a locally installed root's constraints, so a stolen root key can't fake other websites for them. RFC 5280 makes this optional, so the intermediate's copy stays for every other client. |

## Scope
**In scope**
- **The root:**
  - `root.cnf`
  - an encrypted P-384 key
  - a self-signed certificate: CA, Key Usage `keyCertSign` and `cRLSign`
- **The intermediate:**
  - `intermediate.cnf`
  - a key and a CSR, signed by the root
  - `pathlen:0`, and the name constraints of decision 6
- **The leaf profiles** (`server`, `server-client`):
  - SANs per component
  - Key Usage `digitalSignature`
  - EKU per profile
  - `CA:FALSE`
- **Scripts:**
  - create the root
  - create the intermediate
  - make a key and CSR for a component
  - sign a CSR
  - issue every component
  - verify
- **Components:**
  - frontend (also `localhost`, `127.0.0.1`, `::1`)
  - gateway
  - product-service, user-service, order-service, payment-service
  - product-db, user-db, order-db
- **The CI job `pki`**
- **`tls.md`:**
  - the threat model
  - the PKI, with every extension explained
  - the inventory

**Out of scope**
- Using the certificates anywhere (TS-030 onwards)
- SPIFFE URI SANs in the leaves (TS-034)
- Automation and short lifetimes (TS-035)

## Phases
The assignee does the work in every phase; Claude briefs each one, then reviews and completes it.
1. **The root CA:** a config file, an encrypted P-384 key, a self-signed certificate; inspected field by field.
2. **The intermediate:** its key and CSR, signed by the root with `openssl ca`; `pathlen:0` and the name constraints.
3. **Leaf profiles and issuing:** `server` and `server-client`; key and CSR on the component's side, signing on the CA's side; every component issued.
4. **Proof:**
   - every leaf verifies through the chain
   - a leaf for `example.com` is rejected by the name constraints
   - more negative cases: a wrong name, an expired certificate, a CA that's not ours
5. **Automation, CI and docs:** one command builds everything; the `pki` CI job; `tls.md`.
6. **Questions and close.**

## Acceptance criteria
- [x] AC1: One command creates the root and the intermediate; another issues a leaf for a given component, profile and names.
- [x] AC2: `openssl verify` accepts every leaf against the root through the intermediate, and checks the hostname. A leaf for a name outside the constraints (`example.com`) is rejected.
- [x] AC3: Every extension in every profile is explained in `tls.md`, together with the certificate inventory and the threat model.
- [x] AC4: No key or certificate under `pki/` is tracked by git, and the root key is outside the repository. CI generates its own PKI and runs AC2's checks.

## Technical notes
- **Keys:** `openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-384` (`P-256` for leaves); `-aes256` encrypts the key with a passphrase.
- **Config files:** `prompt = no` and a fixed `distinguished_name` section avoid interactive questions. Name an extensions section with `-extensions` (`req -x509`) or `-extensions` / `x509_extensions` (`openssl ca`).
- **Name constraints syntax:** `nameConstraints = critical, permitted;DNS:tinyshop.internal, permitted;IP:127.0.0.1/255.255.255.255, ...`. A DNS constraint also covers subdomains.
- **Verifying with a hostname:** `openssl verify -CAfile root.crt -untrusted intermediate.crt -verify_hostname <name> leaf.crt`.
- **Git Bash:** paths in `~` work; avoid `MSYS_NO_PATHCONV` issues by not passing `/C=...`-style subjects on the command line (use the config file).

## Learning objectives
- What a CA actually does: sign a public key and names, under rules
- Keys, CSRs, certificates; Basic Constraints, path length, Key Usage, EKU, SAN, name constraints
- Why the root stays offline, and what the intermediate is for

## Questions to answer
Write the answers in `notes/m1_5.md`.
1. What could an attacker who stole the intermediate's key do? And the root's? How do name constraints change the answer?
2. Why does a leaf's private key never need to be sent to the CA?
3. What does `pathlen:0` prevent?
4. Do Windows and Chrome enforce name constraints on a root you install yourself? If they do, should TinyShop's root be constrained too? (It matters in TS-030, when the root goes into the Windows trust store.)

## Definition of done
- [x] All acceptance criteria met
- [x] Questions answered in `notes/`
- [x] The shared definition of done in [README.md](README.md#definition-of-done-applies-to-every-ticket) is met (CI, docs, review, merge)

## Activity log
- 2026-11-19: Created with epic TS-027
- 2026-11-28: Refined: decisions 1-10, phases, final acceptance criteria and questions; 5 → 8 points (scripts, a CI job and `tls.md`). Started (branch `TS-029-private-pki-by-hand`)
- 2026-11-29: Phase 1 done: the root CA (`root.cnf`; key and certificate in `~/.tinyshop-pki/root/`)
- 2026-12-02: Phase 2 done: the intermediate (`intermediate.cnf`; `[intermediate_ext]` and `[name_constraints]` in `root.cnf`), signed by the root with `openssl ca`
- 2026-12-03: Phase 3 done: the signing half of `intermediate.cnf` with the `server` and `server-client` profiles, and `leaf.cnf`; three leaves issued by hand (gateway, payment-service, frontend)
- 2026-12-05: Phase 4 done: eight tests (chain, missing intermediate, wrong name, `example.com` → error 47, expired, foreign root, rogue CA → `pathlen`, revocation and CRL); public snapshot in `notes/evidence/TS-029-pki/`
- 2026-12-05: Phase 5 done: scripts `create-ca.sh`, `issue-leaf.sh`, `issue-all.sh`, `verify-all.sh` (13 positive and 8 negative checks); CI job `pki` (throwaway PKI, required by `ci-passed`); `tinyshop/docs/tls.md`
- 2026-12-05: Phase 6 done: questions 1-4 answered in `notes/m1_5.md`. Question 4 led to decision 11: the root is name-constrained too (`verify-all.sh` test 9), and the PKI was rebuilt with the new root. All acceptance criteria met; In Review
- 2026-12-05: Merged (pull request #56, CI green); Done
