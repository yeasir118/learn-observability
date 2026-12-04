# TinyShop TLS and PKI

How TinyShop protects traffic between its components: the threat model, the private PKI (public key infrastructure) that issues every certificate, the certificate inventory, who trusts what, and runbooks. Decisions D26–D39 in epic [TS-027](../../tickets/TS-027-epic-m1-5-tls-and-service-identity.md) are the reasons behind them. The certificate fields themselves are explained step by step in [notes/m1_5.md](../../notes/m1_5.md#ts-029-a-private-pki-by-hand).

**Status (TS-029):** the PKI exists and is tested in CI, but **no component uses a certificate yet**. All traffic is still plaintext. The edge gets HTTPS in TS-030, the services in TS-031 to TS-033, and client identity (mTLS, mutual TLS) in TS-034.

## 1. Threat model

Written in TS-028, from a packet capture of the system before TLS ([evidence](../../notes/evidence/TS-028-before-tls/)). Every internal hop was readable **and changeable**: HTTP, gRPC over plaintext HTTP/2, and Postgres, apart from the password exchange (SCRAM).

### What we protect
| Asset | Where it travels | Why it matters |
|---|---|---|
| Orders and payments (amounts, products, transaction IDs) | gateway → order, order → payment, order → order-db | reading it is a privacy leak; **changing** it is fraud |
| User data (IDs, names) | gateway → user, order → user, user → user-db | personal data |
| Database contents and sessions | each service → its own database | a hijacked session can read or change anything that role may touch |
| Trace IDs (`traceparent`) | every hop | they link one request's calls together, which helps an attacker map the system |

### Who could attack, and from where
| Attacker | Position | What they can do without TLS |
|---|---|---|
| A compromised container | every network it's on | read and change its neighbours' traffic (Docker allows raw network access by default, so it can ARP-spoof its way into the middle) |
| Someone on the same local network | the published port 8000 | read and change other devices' shop traffic |
| A program on the host | `localhost:8000`, the debug database proxies | talk to the shop; with a password, to a database |
| A recorder ("harvest now, decrypt later") | anywhere | store traffic today, decrypt it with a future quantum computer |
| Someone with access to Docker | the whole machine | anything. **Trusted by definition**: TLS can't stop them |

### The hops, by priority (risk = how exposed × how bad)
| Priority | Hop | Why | Fixed by |
|---|---|---|---|
| 1 | browser → frontend | the only hop reachable from outside the machine | TS-030 |
| 2 | each service → its own database | all stored data | TS-033, TS-034 |
| 2 | order → payment (gRPC) | money: an amount changed on the way | TS-032, TS-034 |
| 3 | gateway → services; order → user, product | the most members on one network (backend-network) | TS-031, TS-034 |
| 4 | frontend → gateway | the same data as hop 1, but only 2 containers see it | TS-031 |
| 5 | host → debug database proxies | data queried by hand | TS-033 (TLS runs end to end through `socat`) |
| 6 | k6 → frontend | test data | TS-030, TS-031 |

### What TLS doesn't fix
| Not fixed by TLS | What covers it instead |
|---|---|
| A compromised service (it holds valid keys) | caller allow-lists by identity (D34, TS-034); least-privilege database roles |
| A stolen private key | per-component keys (D32); short lifetimes (D37) |
| A misused CA | name constraints (D29); trusting the TinyShop root only where needed (D30) |
| Verification switched off | never off, anywhere (D30); the TLS matrix tests it (D38) |
| Authorization (*what* a caller may do) | allow-lists (TS-034); the services' own rules |
| Metadata (addresses, ports, SNI, timing, sizes) | accepted for this lab |
| Application bugs, data at rest, availability | validation ([contracts.md](contracts.md)); out of scope; renewal and alerts (TS-035, TS-036) |

## 2. The PKI

```
TinyShop Root CA          ECDSA P-384, 10 years   key encrypted, outside the repository; signs only intermediates; name-constrained
  └── TinyShop Issuing CA   ECDSA P-384, 2 years    pathlen:0, name-constrained; signs every leaf
        └── <component>.tinyshop.internal           ECDSA P-256, 30 days, profile server or server-client
```

**Why two tiers (D28):** the root's key is used almost never, so it can stay offline. If the intermediate's key leaks, the intermediate is replaced and the root, which every trust store holds, stays.

### Where things are
| What | Where | In git? |
|---|---|---|
| The rules: OpenSSL configs and scripts | `tinyshop/infrastructure/pki/` | yes |
| The root's key, certificate and records | `~/.tinyshop-pki/root/` (override: `TINYSHOP_ROOT_DIR`) | **never** |
| The intermediate, leaves, CA records, `root.crt` copy | `tinyshop/infrastructure/pki/out/` (override: `TINYSHOP_PKI_OUT`) | no (git-ignored) |
| A frozen public snapshot (certificates, CSRs, CRL; no keys) | [notes/evidence/TS-029-pki/](../../notes/evidence/TS-029-pki/README.md) | yes |

| File | Purpose |
|---|---|
| `root.cnf` | the root's own certificate (`openssl req`), and its rules for signing the intermediate (`openssl ca`) |
| `intermediate.cnf` | the intermediate's CSR, and its rules and **leaf profiles** for signing leaves |
| `leaf.cnf` | a component's CSR; the names come from `LEAF_CN` and `LEAF_SAN` |
| `create-ca.sh` | creates the root (if missing) and the intermediate (never overwrites one) |
| `issue-leaf.sh` | `<component> <server\|server-client> <SAN list>`: a new key and CSR, then signing |
| `issue-all.sh` | every component in the inventory (§3) |
| `verify-all.sh` | proves what the PKI accepts and rejects (§2.4); CI's `pki` job runs it |

If `root.cnf` changes, the root must be **recreated** (a certificate can't be edited), and with it the intermediate and every leaf. That happened once, in TS-029 phase 6, when the root got its name constraints.

**One rule behind every file: the requester asks, the signer decides.** A CSR carries only a name, a public key and, for a leaf, its SAN. Everything else (is it a CA, what may it do, for how long) comes from the **signer's** config. That's why the intermediate's rules live in `root.cnf`, and the leaf profiles in `intermediate.cnf`. A private key never leaves the component it belongs to: only the CSR goes to the CA.

### 2.1 The root (`root.cnf`, `[root_ext]`)
| Extension | Value | Why |
|---|---|---|
| Basic Constraints | `critical, CA:TRUE, pathlen:1` | a CA, with at most **one** CA below it. A second safety net behind the intermediate's own `pathlen:0` |
| Key Usage | `critical, keyCertSign, cRLSign` | its key may only sign certificates and revocation lists |
| Subject Key Identifier | `hash` | a fingerprint of its key; certificates it signs carry it as their Authority Key Identifier, so verifiers find the right signer by **key**, not by name |
| Name Constraints | `critical`, the same list as the intermediate (§2.2) | the root goes into the Windows trust store (TS-030). If its key were stolen, the thief could sign a new intermediate **without** constraints; the root's own list still stops it from faking any other website, for clients that apply constraints on a trust anchor (below) |
| SAN, EKU | none | nobody connects to a root by name; an EKU would limit everything below it |

**Which clients apply a root's name constraints?** The standard (RFC 5280) leaves it optional for a trust anchor. Chrome and Edge do for locally installed roots since version 112 (the opt-out policy, `EnforceLocalAnchorConstraintsEnabled`, is now obsolete in Edge). Firefox (NSS) and OpenSSL, which every TinyShop container uses, do too. That's why the **intermediate keeps its own copy**: constraints on a certificate *inside* the chain must be applied by every client. Decided in TS-029, question 4.

Signed with SHA-384. `critical` means: a program that doesn't understand this extension must reject the certificate.

### 2.2 The intermediate (`root.cnf`, `[intermediate_ext]`)
| Extension | Value | Why |
|---|---|---|
| Basic Constraints | `critical, CA:TRUE, pathlen:0` | a CA that may sign leaves only; no CA below it |
| Key Usage | `critical, keyCertSign, cRLSign` | sign certificates and revocation lists |
| Extended Key Usage (EKU) | `serverAuth, clientAuth` | everything below it is for TLS servers and clients; it can't issue, say, code-signing certificates |
| Subject / Authority Key Identifier | `hash` / `keyid:always` | chain building by key |
| Name Constraints | `critical`, permitted: DNS `tinyshop.internal` (and every name under it), DNS `localhost`, IP `127.0.0.1` and `::1` (exactly), URI `tinyshop.internal` | every leaf name outside this list is rejected by the **client**, even with a valid signature (D29). The URI entry covers the SPIFFE IDs of TS-034 (`spiffe://tinyshop.internal/<service>`) |

Its key is **not** encrypted: it signs unattended (scripts, CI). It's protected by the git-ignored folder, its 2-year lifetime and the name constraints.

### 2.3 The leaf profiles (`intermediate.cnf`)
| Extension | `server` (`[server_ext]`) | `server-client` (`[server_client_ext]`) | Why |
|---|---|---|---|
| Basic Constraints | `critical, CA:FALSE` | the same | not a CA: a stolen leaf key can't sign certificates |
| Key Usage | `critical, digitalSignature` | the same | in TLS 1.3 a leaf's key only signs the handshake (CertificateVerify). No `keyEncipherment`: that was RSA key exchange, gone in TLS 1.3 |
| EKU | `serverAuth` | `serverAuth, clientAuth` | the only difference: may it also prove who it is **as a client** (mTLS, TS-034)? Least privilege: only components that call others get `clientAuth` |
| SAN | from the CSR | from the CSR | only the component knows its names. Clients check the SAN; the CN is just a label |
| Subject / Authority Key Identifier | `hash` / `keyid:always` | the same | chain building by key |

Leaves are signed with SHA-256, for 30 days. `copy_extensions = copy` brings the SAN in from the CSR. It's safe because it copies only extensions the profile **doesn't** set: a CSR asking for `CA:TRUE` still gets `CA:FALSE`. Every profile must therefore always set `basicConstraints`, `keyUsage` and `extendedKeyUsage`.

The CA's naming policy (`policy_leaf`, `policy_intermediate`): the CSR's `O` (Organization) must equal the signer's (`TinyShop`), and a `CN` must be present.

### 2.4 What the PKI rejects (tested)
`verify-all.sh` proves each of these with the **exact** error code, so a test that fails for the wrong reason doesn't pass. CI runs it on every push (the `pki` job, on a throwaway PKI).

| Attack or mistake | Rejected by | `openssl verify` error |
|---|---|---|
| a server sends its leaf without the intermediate | no chain to the root | 20: unable to get local issuer certificate |
| a genuine certificate used for another name / IP | the SAN check | 62: hostname mismatch / 64: IP address mismatch |
| a leaf for `www.example.com`, really signed by our intermediate | the name constraints | 47: permitted subtree violation |
| a certificate past its 30 days | the validity dates | 10: certificate has expired |
| another root, even with **our root's name**, issues a TinyShop name | the trust store (signatures are checked by key) | 20: unable to get local issuer certificate |
| a CA made below the intermediate with its stolen key | `pathlen` (intermediate and root) | 25: path length constraint exceeded |
| a `server` certificate used as a client | EKU | 26: unsuitable certificate purpose |
| the root's stolen key signs an intermediate **without** constraints, which issues `www.example.com` | the root's own name constraints | 47: permitted subtree violation (needs the root's key, so it runs in CI and when `TINYSHOP_ROOT_PASS` is set) |
| a revoked certificate | the CRL, **only if the client checks it** | 23: certificate revoked |

### 2.5 Revocation
The intermediate can revoke a certificate and publish a CRL (Certificate Revocation List), valid 7 days (`crlnumber`, `default_crl_days` in `[issuing_ca]`). This was practised once in TS-029. **TinyShop doesn't rely on it (D37):** many clients don't check revocation at all, so short lifetimes are the real limit on a stolen key. A stolen key stops being useful when its certificate expires, checked or not.

### 2.6 What a stolen key gives an attacker
| Stolen key | They can | Recovery |
|---|---|---|
| a leaf's | be that one component, until its certificate expires (at most 30 days) | issue a new leaf; revoke the old one |
| the intermediate's | issue certificates for **any TinyShop name**, but nothing outside the name constraints, and no further CAs | a new intermediate from the root; reissue every leaf |
| the root's | any TinyShop name, through new intermediates of their own; nothing outside the root's name constraints for clients that apply them (§2.1) | a new root, replaced in **every** trust store. That's why its key is encrypted, offline, and used only every 2 years |

## 3. Certificate inventory
Issued by `issue-all.sh`. The CN (Common Name) is `<component>.tinyshop.internal`. Lifetime: 30 days.

| Component | Profile | Names (SAN) | Why this profile |
|---|---|---|---|
| frontend | server-client | `frontend.tinyshop.internal`, `localhost`, `127.0.0.1`, `::1` | serves the browser (reached as `localhost` from the host); calls the gateway |
| gateway | server-client | `gateway.tinyshop.internal` | serves the frontend; calls product, user and order services |
| product-service | server-client | `product-service.tinyshop.internal` | serves the gateway and order-service; calls product-db |
| user-service | server-client | `user-service.tinyshop.internal` | serves the gateway and order-service; calls user-db |
| order-service | server-client | `order-service.tinyshop.internal` | serves the gateway; calls user, product, payment services and order-db |
| payment-service | server | `payment-service.tinyshop.internal` | only answers order-service |
| product-db | server | `product-db.tinyshop.internal` | only answers |
| user-db | server | `user-db.tinyshop.internal` | only answers |
| order-db | server | `order-db.tinyshop.internal` | only answers |

A server sends `<component>.chain.crt`: its own certificate, then the intermediate. It never sends the root: clients must already have it.

## 4. Who trusts what
Nothing trusts the TinyShop root yet. The rule from TS-030 on (D30):
- **Every internal client trusts only the TinyShop root**, not the operating system's public roots, and **always checks the hostname**. No "accept any certificate" anywhere, not even in development.
- **The root goes into the Windows trust store** only so the browser can reach the frontend (TS-030). The root carries the same name constraints as the intermediate, so for Chrome, Edge and Firefox it can vouch only for TinyShop's names, even if its key were stolen (§2.1). It's still a real trust decision: remove it when you no longer need it.

## 5. Runbooks
All commands run in Git Bash (or any Linux shell) from `tinyshop/infrastructure/pki/`.

### Build the PKI (first time)
```bash
read -rs -p "Root passphrase: " TINYSHOP_ROOT_PASS; echo; export TINYSHOP_ROOT_PASS   # never on a command line
./create-ca.sh          # the root (if missing) and the intermediate
./issue-all.sh          # a leaf for every component
./verify-all.sh         # "All tests passed."
```
`create-ca.sh` reuses an existing root and **refuses** to overwrite an existing intermediate: replacing a CA must be deliberate.

### Issue or renew one leaf
```bash
./issue-leaf.sh gateway server-client "DNS:gateway.tinyshop.internal"
```
Every run makes a **new key** and a new certificate. The old certificate stays valid until it expires (or is revoked). Renew before the 30 days are up; until TS-035 automates it, check expiry with:
```bash
for d in out/leaves/*/; do c=$(basename "$d"); echo "$c: $(openssl x509 -in "$d$c.crt" -noout -enddate)"; done
```

### Revoke a leaf
```bash
cd out/intermediate
grep "<component>" db/index.txt                       # find its serial
openssl ca -config ../../intermediate.cnf -revoke db/certs/<serial>.pem -crl_reason superseded   # or keyCompromise
openssl ca -config ../../intermediate.cnf -gencrl -out crl.pem
```

### Test the scripts without touching the real PKI
```bash
export TINYSHOP_ROOT_DIR=/tmp/pki-test/root TINYSHOP_PKI_OUT=/tmp/pki-test/out TINYSHOP_ROOT_PASS=$(openssl rand -hex 32)
./create-ca.sh && ./issue-all.sh && ./verify-all.sh
unset TINYSHOP_ROOT_DIR TINYSHOP_PKI_OUT TINYSHOP_ROOT_PASS; rm -rf /tmp/pki-test
```

### Still to be written
- Install and remove the root on Windows (TS-030)
- Rotate the intermediate; reload a renewed certificate per component without downtime (TS-035)
- Respond to a leaked key (TS-036)

## 6. Private keys (D32)
- Never in git: `.gitignore` excludes `*.key`, `*.pem` and `pki/out/`, even in the evidence folder.
- The root key stays on your machine, encrypted (AES-256 with a passphrase that's only read with `read -rs`).
- The scripts create keys readable by their owner only (`umask 077`; enforced on Linux, not on Windows).
- CI builds a throwaway PKI with a random passphrase in `runner.temp`; nothing is kept.
- From TS-030 on, each container gets **only its own** key, read-only.
