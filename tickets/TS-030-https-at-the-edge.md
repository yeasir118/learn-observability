---
key: TS-030
title: HTTPS at the edge
type: Story
status: In Progress
priority: High
points: 5
assignee: yeasir118
reporter: claude
epic: TS-027
labels: [m1.5, tls, nginx, browser]
depends_on: [TS-029]
created: 2026-11-19
---

# TS-030: HTTPS at the edge

## Summary
The shop is served over HTTPS:
- nginx terminates TLS with the frontend's certificate from the TinyShop PKI
- plain HTTP only redirects
- your browser trusts the TinyShop root because you installed it on purpose, and you know how to remove it

The load generator and the CI smoke test speak HTTPS too, and verify the certificate.

## Background
- Epic TS-027, decisions:
  - D30: trust only our root, never switch verification off
  - D31: Mozilla's intermediate profile at the edge
  - D32: keys
  - D33: ports
  - D38: proof
  - D39: `tls.md`
- TS-029:
  - the PKI and its scripts (`tinyshop/infrastructure/pki/`)
  - the frontend's leaf: `server-client`, names `frontend.tinyshop.internal`, `localhost`, `127.0.0.1`, `::1`
  - the root is name-constrained (decision 11), which limits what installing it risks
- TS-028: hop 1 (browser → frontend) is the first priority of the threat model: the only hop reachable from outside the machine.
- Today: nginx (unprivileged, uid 101) listens on plain HTTP 8080, published as `8000:8080`. The k6 load generator uses `BASE_URL=http://frontend:8080`.

## Decisions (refinement, 2026-12-05)
| # | Decision | Why |
|---|---|---|
| 1 | **Ports:** nginx listens on **8443 (HTTPS)** and **8080 (HTTP, redirect only)** inside the container. Compose publishes **`8443:8443`** and **`8000:8080`**. The browser uses `https://localhost:8443`. | The unprivileged nginx can't bind below 1024. On the host, 8443 can't clash with anything already using 443, and `http://localhost:8000` (the old address) keeps working by redirecting. Closes the epic's open question on edge ports. |
| 2 | **The redirect names the HTTPS port explicitly** (`https://$host:8443$request_uri`). | nginx can't know Docker's port mapping, and the scheme changes, so a relative redirect can't work here. The port is written in one place, next to the Compose mapping. |
| 3 | **HSTS (HTTP Strict Transport Security) is not sent for `localhost`.** It's sent only for `frontend.tinyshop.internal`, with a short `max-age`, to see it work. | HSTS applies to a host name on **every** port, so HSTS on `localhost` would force HTTPS on every other local development server in that browser. Closes the epic's open question on HSTS. |
| 4 | **TLS settings: Mozilla's intermediate profile** (TLS 1.2 and 1.3, its cipher list), **HTTP/2** on, **`server_tokens off`**. Key exchange: OpenSSL's defaults, which include the post-quantum hybrid. | D31: the edge serves browsers we don't control, so it allows TLS 1.2. Inside, between our own components, TLS 1.3 only (TS-031). |
| 5 | **The certificate and key come from `pki/out/leaves/frontend/`, mounted read-only.** They're never copied into the image and never committed. The server sends the chain file (leaf + intermediate). | D32. An image with a key inside is a key anyone with the image has. |
| 6 | **The root goes into the Windows *current user* trust store** (`certutil -user`), not the machine store. Install and removal are runbooks in `tls.md`. | No administrator rights needed, it affects only your account, and it's easy to undo. Chrome and Edge use it; Firefox has its own store (noted in the runbook). |
| 7 | **k6 trusts only the TinyShop root** (`SSL_CERT_FILE`) and calls the frontend by a name in its certificate: `frontend.tinyshop.internal`, a Compose network alias. | D30: verification always on, against our root only. `frontend` alone isn't in the certificate's SAN, so it would fail the name check. |
| 8 | **CI's `system` job builds a throwaway PKI** (the same scripts as the `pki` job) before starting the stack. | The stack now needs a certificate to start. CI never sees your real PKI. |

## Scope
**In scope**
- **nginx:**
  - an HTTPS server on 8443 (decision 4), and the HTTP server on 8080 redirecting
  - HSTS as decided
  - `X-Forwarded-Proto` now `https`
  - the health check over HTTPS
- **Compose:**
  - the ports
  - the read-only mount of the certificate and key
  - the `frontend.tinyshop.internal` alias
- **The TinyShop root in the Windows trust store,** with install and removal runbooks in `tls.md`
- **k6 over HTTPS:**
  - `SSL_CERT_FILE` and the new `BASE_URL`
  - its `http_req_tls_handshaking` numbers compared with `phase-1-baseline`
- **A scan of the edge with `testssl.sh`,** findings recorded
- **CI:** the `system` job (a throwaway PKI, the smoke test over HTTPS); the reachability matrix's browser row
- **Docs:** `tls.md`, architecture.md, contracts.md, the load README

**Out of scope**
- TLS behind nginx: nginx → gateway, and the services (TS-031)
- Automatic renewal (TS-035). Until then, the frontend's 30-day certificate is reissued by hand (`issue-leaf.sh`).

## Phases
The assignee does the work in every phase; Claude briefs each one, then reviews and completes it.
1. **First HTTPS response:**
   - nginx gets the certificate, key and HTTPS server
   - Compose ports, mount and alias
   - checked with `curl` and `openssl s_client` against our root, before any browser trust
2. **Redirect, headers and health:**
   - HTTP → HTTPS
   - HSTS (decision 3)
   - `server_tokens off`, `X-Forwarded-Proto`
   - the health check over HTTPS
3. **The browser:**
   - install the root (user store), open `https://localhost:8443` with no warning
   - what the browser checked, in order
   - removal tested once
   - runbooks in `tls.md`
4. **k6 and CI:**
   - k6 over HTTPS with `SSL_CERT_FILE`
   - TLS handshake time compared with the baseline
   - the `system` job's throwaway PKI, the smoke test and the reachability matrix over HTTPS
5. **Scan, docs, questions and close:** `testssl.sh` findings, the docs, the questions.

## Acceptance criteria
- [ ] AC1: With the root installed, the browser opens `https://localhost:8443` without a warning; `http://localhost:8000` redirects to it.
- [ ] AC2: The edge accepts only TLS 1.2 and 1.3, with Mozilla's intermediate profile, shown with `openssl s_client` and `testssl.sh` (findings recorded).
- [ ] AC3: The smoke test runs over HTTPS in CI, trusting only the TinyShop root and checking the hostname; CI builds its own throwaway PKI.
- [ ] AC4: The frontend's key is mounted read-only, and is in neither the image nor git.
- [ ] AC5: Installing and removing the root are documented in `tls.md` and tested once each.

## Learning objectives
- Server authentication on the web: what the browser checks, and in which order
- Terminating TLS at a reverse proxy, and what that means for the hops behind it
- Why the edge still allows TLS 1.2, and what HSTS does (and how it can bite)
- What installing a root certificate really means for your machine

## Questions to answer
Write the answers in `notes/m1_5.md`.
1. When you open `https://localhost:8443`, what does the browser check before showing the page, and in what order? Which check would fail if the root weren't installed, if the certificate had expired, or if you used `https://127.0.0.2:8443`?
2. After this ticket, which parts of a request are encrypted between the browser and the gateway, and which aren't? What can someone on edge-network still see?
3. Why does the edge allow TLS 1.2 when everything inside will use only 1.3?
4. What would HSTS on `localhost` do to your other local projects? How do you undo it in Chrome?
5. With the root in your trust store, what could someone who stole its key do to your machine? What limits it?

## Activity log
- 2026-11-19: Created with epic TS-027
- 2026-12-05: Refined: decisions 1-8 (ports 8443/8000, HSTS only for `frontend.tinyshop.internal`, the user trust store, k6 by name with `SSL_CERT_FILE`, a throwaway PKI in CI), phases, final acceptance criteria and questions. Started (branch `TS-030-https-at-edge`)
- 2026-12-05: Phase 1 done: nginx serves HTTPS on 8443 (Mozilla intermediate, HTTP/2; TLS 1.3 with X25519MLKEM768, TLS 1.2, TLS 1.1 refused), certificate and key mounted read-only, alias `frontend.tinyshop.internal`
- 2026-12-07: Phase 2 done: 8000 only redirects (301 to https on 8443), HSTS `max-age=300` only for `frontend.tinyshop.internal` (`add_header_inherit merge`), `server_tokens off`, the health check over HTTPS against our root
