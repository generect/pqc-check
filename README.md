# pqc-check

Is your TLS and SSH post-quantum yet? One script, read-only probes, a verdict per endpoint.

```
$ ./pqc-check tls www.google.com tls-v1-2.badssl.com:1012 ecc256.badssl.com
host                 port  tls      group (browser-like offer)  hybrid-only works  legacy TLS  leaf key  CA keys                  verdict
ecc256.badssl.com    443   TLSv1.2  prime256v1                  no                 1.1,1.0     EC-P256   EC-P384,EC-P384,EC-P384  NO-TLS1.3 (PQ impossible) | accepts TLS 1.1,1.0; leaf P-256 (LE recommends P-384)
tls-v1-2.badssl.com  1012  TLSv1.2  prime256v1                  no                 -           RSA-2048  RSA-2048,RSA-4096        NO-TLS1.3 (PQ impossible) | leaf RSA-2048 (LE recommends RSA-3072)
www.google.com       443   TLSv1.3  X25519MLKEM768              yes                1.1,1.0     EC-P256   EC-P256,EC-P384          PQ-HYBRID | accepts TLS 1.1,1.0; CA key P-256: Chrome distrust 2027-03-15; leaf P-256 (LE recommends P-384)

$ ./pqc-check ssh github.com
host        port  banner    negotiated kex         PQ kex offered                  host key     auth offered  verdict
github.com  22    91c8027f  mlkem768x25519-sha256  mlkem768x25519,sntrup761x25519  ssh-ed25519  publickey     PQ-HYBRID (ML-KEM)
```

Real output, 2026-12-05. Google already negotiates the hybrid but still chains to a P-256 CA key. The badssl.com test hosts are deliberately old.

## Why now

In the first week of December 2026 the advice changed from "plan the migration" to "do it now":

- **Dec 2, NSA, CISA and ONCD.** AI labs disclosed "recent discoveries that impact the security of some cryptographic systems currently in use". NSA asked to move to post-quantum cryptography immediately, to go to TLS 1.3, and, for the first time, allowed the X25519MLKEM768 hybrid. ([NSA](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/), [CISA](https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities))
- **Dec 3, Chrome.** From March 15, 2027 Chrome intends to stop trusting CA keys on ECDSA P-256, and it encourages sites to adopt X25519MLKEM768. ([blog.google](https://blog.google/security/keeping-https-connections-safe-in-chrome/))
- **Dec 3, Let's Encrypt.** Its ECDSA roots and intermediates use P-384. It recommends 384-bit ECDSA or 3072-bit RSA for your certificates and aims to ship post-quantum (ML-DSA, Merkle Tree) certificates in early February 2027. ([letsencrypt.org](https://letsencrypt.org/2026/12/03/crypto-algorithms))
- **Dec 3, NIST.** It is confident in its PQC standards and will publish a more aggressive deprecation timeline. ([nist.gov](https://www.nist.gov/pqc/nist-statement-implications-recent-research-cryptography-security))
- **Dec 5, OpenAI and Anthropic.** While testing unreleased models, both found weaknesses in some of the cryptography that protects the internet. The weaknesses do not affect NIST's post-quantum standards. Both are moving their own systems by the first half of 2027. ([openai.com](https://openai.com/index/joint-statement-recent-advances-cryptography/))

A practical reading by Filippo Valsorda: get key exchange to ML-KEM hybrids first, then move authentication off 256-bit curves. ([words.filippo.io](https://words.filippo.io/nsa-advisory/))

Key exchange comes first because recorded traffic can be decrypted later ("harvest now, decrypt later"). Certificates and signatures matter only at handshake time, so they come second.

## Quick start

```bash
git clone https://github.com/generect/pqc-check && cd pqc-check
./pqc-check selftest                               # sanity: public hosts give the expected verdicts
./pqc-check tls example.com api.example.com mail.example.com:25 mail.example.com:993 db.example.com:5432
./pqc-check tls 203.0.113.5:443/example.com       # an origin behind a CDN, by IP with the right SNI
./pqc-check ssh example.com:22 build.example.com
sudo ./pqc-check host                              # on a server: can its OpenSSL/OpenSSH/nginx do ML-KEM at all?
```

Requirements: bash and either OpenSSL >= 3.5 plus OpenSSH >= 9.9 locally, or Docker. Ubuntu 22.04 and 24.04 ship OpenSSL 3.0, which cannot speak ML-KEM. In that case the script builds a small Alpine image from the bundled `Dockerfile` once and runs the probes inside it.

`PQC_CHECK_FORMAT=tsv` gives tab-separated output for scripts. `PQC_CHECK_JOBS` and `PQC_CHECK_TIMEOUT` tune parallelism and timeouts.

## What it checks

`tls HOST[:PORT]`. Port 443 is the default. 25/587, 143, 110, 21, 5432, 3306, 389 and 5222 use the matching STARTTLS, so mail and databases work too. On any other port the probe tries plain TLS first and then the PostgreSQL and MySQL STARTTLS, so a database published on 5431 or 3307 is measured too.

| column | meaning |
|---|---|
| group (browser-like offer) | the key exchange you get when the client offers `X25519MLKEM768` first, like current Chrome and Firefox do |
| hybrid-only works | the handshake still succeeds when the client offers *only* `X25519MLKEM768`, so the server really supports it |
| legacy TLS | TLS 1.0 or 1.1 still accepted |
| leaf key / CA keys | key types in the chain the server sends. A P-256 CA key gets flagged for the Chrome 2027-03-15 cut-off |

Verdicts: `PQ-HYBRID`, `PQ-CAPABLE` (the server supports it but prefers something else), `CLASSICAL` (TLS 1.3 without ML-KEM), `NO-TLS1.3` (TLS 1.2 or lower, where PQ is impossible), `LEGACY-ONLY`, `FAIL (...)`.

`ssh HOST[:PORT]` shows the key exchange a current OpenSSH client actually negotiates, which post-quantum KEX the server offers, and whether the server offers password login. It never logs in: it uses `PreferredAuthentications=none` and stops after key exchange.

`host` runs on the server itself. It prints the OpenSSL, OpenSSH and nginx versions, whether nginx was built against an OpenSSL that can do ML-KEM, any `ssl_ecdh_curve` override, the effective `sshd -T` key exchange list, password-login settings, and containers that terminate TLS. Containers often run a newer OpenSSL than the host.

Everything is read-only: TLS handshakes, an SSH key exchange, and local config reads.

## What we learned auditing a small real fleet

We ran this against roughly 50 endpoints and 10 servers of a startup. Lessons that will likely apply to you:

1. **Your CDN may already support PQ and still not use it.** One zone was created years ago with TLS 1.3 off and minimum TLS 1.0. Edge PQ only works over TLS 1.3. One toggle moved 11 domains to X25519MLKEM768.
2. **On Ubuntu 22.04/24.04, nginx from packages cannot do ML-KEM.** It links to OpenSSL 3.0. Ubuntu 26.04 LTS ships OpenSSL 3.5.5, nginx 1.28.3 and OpenSSH 10.2. Caddy (Go >= 1.24) and anything on OpenSSL 3.5's default group list (Debian 13, Alpine >= 3.22 images) negotiate it without configuration.
3. **Containers run ahead of the host.** On the same mail server, IMAP (Dovecot) negotiated ML-KEM out of the box, while SMTP (Postfix) did not. Postfix keeps its own group list (`tls_eecdh_auto_curves`), and that list had no ML-KEM.
4. **SSH is in better shape than you think.** OpenSSH >= 9.0 uses the `sntrup761x25519` post-quantum hybrid by default, and every server we checked negotiated it. `mlkem768x25519` needs OpenSSH >= 9.9.
5. **Probe database ports too.** A database is a TLS endpoint like any other, and `pqc-check tls db.example.com:5432` speaks the PostgreSQL and MySQL STARTTLS. Database images often ship with `ssl = off`, and PostgreSQL offers hybrid groups only from version 18 (`ssl_groups`).
6. **Certificate renewals copied between servers can be time bombs.** A renewal config referenced an ACME account that only existed on the old server. `certbot renew --dry-run` passed because it uses the staging account. Only a real forced renewal showed the failure.

## Fixing what it finds

See [docs/fix-playbook.md](docs/fix-playbook.md): Cloudflare, nginx, Caddy, Apache, HAProxy, Postfix, Dovecot, PostgreSQL, OpenSSH, certificates, and the traps we hit.

## Use it from an AI agent

`SKILL.md` is a Claude Code / Agent Skills file. Copy the folder to `~/.claude/skills/pqc-check/`, or point your agent at the repo. It explains when to run each probe, how to read the verdicts, and which changes are safe to make without locking yourself out.

## License

MIT
