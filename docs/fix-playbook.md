# Fix playbook

Order of work. Do the first item everywhere before you start the second.

1. **Key exchange to a hybrid** (`X25519MLKEM768` in TLS, `mlkem768x25519` or `sntrup761x25519` in SSH). This protects traffic that is recorded today.
2. **No TLS below 1.2, and TLS 1.3 everywhere.** Hybrid key exchange exists only in TLS 1.3.
3. **Certificates off P-256 and RSA-2048:** ECDSA P-384 or RSA-3072 now, ML-DSA when your CA ships it.
4. **Inventory and re-check.** Re-run `pqc-check` after every change, and again on a calendar date.

Every snippet below is marked **[tested]** (we ran it and re-probed) or **[reported]** (taken from vendor docs or practitioners, not run by us).

---

## Is your OpenSSL new enough?

Hybrid ML-KEM in TLS needs **OpenSSL >= 3.5** in the process that terminates TLS. Check the library the server actually runs with, not the `openssl` binary:

```bash
nginx -V 2>&1 | grep -o 'built with OpenSSL [^ ]*'      # nginx
ldd "$(command -v postfix 2>/dev/null || echo /usr/sbin/postfix)" | grep libssl
docker exec <container> openssl version                 # containers usually run ahead of the host
```

| distro | OpenSSL | OpenSSH | nginx |
|---|---|---|---|
| Ubuntu 22.04 | 3.0.2 | 8.9 (sntrup761 yes, ML-KEM no) | 1.18 |
| Ubuntu 24.04 | 3.0.13 | 9.6 (sntrup761 yes, ML-KEM no) | 1.24 |
| Ubuntu 26.04 | 3.5.5 | 10.2 (ML-KEM by default) | 1.28.3 |
| Debian 13 | 3.5.x | | |
| Alpine 3.22 | 3.5.x | 10.0 | |

[tested: 22.04 and 24.04 on our servers, 26.04 with `apt-cache policy` in `ubuntu:26.04`, Alpine 3.22 in our probe image, Debian 13 OpenSSL in `postgres:18`]

OpenSSL 3.5's **default** group list already prefers `X25519MLKEM768`. Apps that keep the default get the hybrid for free; Dovecot did. Apps that set their own list (Postfix, PostgreSQL, an old `ssl_ecdh_curve` line in nginx) need a one-line change. [tested]

---

## Cloudflare (or another CDN)

- **SSL/TLS → Edge Certificates → TLS 1.3: On.** Old zones can still have it off. Without TLS 1.3 the edge cannot use ML-KEM, even though Cloudflare supports it. [tested: 11 domains went from `TLSv1.2/X25519` to `TLSv1.3/X25519MLKEM768` within a minute]
- **Minimum TLS Version: TLS 1.2.** [tested]
- The edge only protects browser → Cloudflare. Cloudflare → origin is post-quantum only if the origin speaks ML-KEM. Probe the origin directly, by IP with the right SNI: `pqc-check tls 203.0.113.5:443/example.com`. [tested]
- Do **not** turn on a "post-quantum required" or compliance mode until every origin, and every third-party host your Workers call, supports ML-KEM. Otherwise expect 525 errors. [reported]
- **Certificate chain.** Universal SSL certificates issued by Google Trust Services `WE1` chain to a **P-256 CA key**, which Chrome plans to distrust from 2027-03-15. Cloudflare's CEO says certificates will be upgraded automatically. Re-run `pqc-check tls` on your proxied domains before February 2027 and watch the `CA keys` column. [tested: chain; reported: Cloudflare's plan]

## nginx

Needs nginx built against OpenSSL >= 3.5 (Ubuntu 26.04, Debian 13, the official `nginx:alpine` image, or your own build).

```nginx
ssl_protocols TLSv1.2 TLSv1.3;
ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1:secp384r1;
```

- If you keep `ssl_ecdh_curve` from an old guide (for example `secp384r1` alone), it silently removes ML-KEM. Delete the line or put `X25519MLKEM768` first. [reported, matches how OpenSSL group lists work]
- Two practitioners report that `ssl_prefer_server_ciphers on` behind Cloudflare gave 525 errors after HelloRetryRequest once ML-KEM was enabled on the origin, and that `off` fixed it. Test through the CDN, not only with `openssl s_client`. [reported, not reproduced]
- On Ubuntu 22.04/24.04 there is **no packaged way** to do this: neither the archive nor nginx.org packages ship OpenSSL 3.5. Your options are an OS upgrade to 26.04, a TLS-terminating container on the same host (`nginx:alpine`, Caddy), or putting the domain behind a CDN and accepting the classical origin hop. Avoid hand-built OpenSSL/OpenSSH on production unless you will also own their security updates.

## Caddy

Builds on Go >= 1.24 negotiate `X25519MLKEM768` by default. Nothing to configure. [tested: Caddy 2.11.9; the Go version rule is from Go's release notes]

## Apache httpd (OpenSSL >= 3.5)

```apache
SSLOpenSSLConfCmd Groups X25519MLKEM768:X25519:prime256v1:secp384r1
```
[reported]

## HAProxy

HAProxy published a two-line guide and an online tester; use their docs for your version. [reported]

## Postfix (SMTP, opportunistic TLS)

Postfix keeps its own list, `tls_eecdh_auto_curves`, and its default has no ML-KEM even when OpenSSL 3.5 is underneath. Test the client side first, without sending mail:

```bash
posttls-finger -c -l may -o smtp_tls_loglevel=1 \
  -o tls_eecdh_auto_curves='X25519MLKEM768 X25519 X448 prime256v1 secp384r1 secp521r1' \
  '[gmail-smtp-in.l.google.com]:25' | grep key-exchange
# -> key-exchange X25519MLKEM768   (without the -o line: x25519)
```

Then set it (in mailcow put it in `data/conf/postfix/extra.cf`, which is appended to `main.cf` on start):

```
tls_eecdh_auto_curves = X25519MLKEM768 X25519 X448 prime256v1 secp384r1 secp521r1
```

`postfix reload`, then `pqc-check tls mail.example.com:25 mail.example.com:465 mail.example.com:587`. Clients that only know X25519 still connect. [tested: Postfix 3.10.12 + OpenSSL 3.5.6; Gmail MX and a commercial SMTP relay both negotiated X25519MLKEM768]

## Dovecot (IMAP/POP3)

With OpenSSL 3.5 and an empty `ssl_curve_list` (the default), Dovecot already negotiates `X25519MLKEM768`. [tested: Dovecot 2.3.21.1]

## PostgreSQL

First make sure TLS is on at all: `SHOW ssl;`. If remote clients connect without TLS, that traffic is plaintext today:

```sql
SELECT s.ssl, s.version, count(*) FROM pg_stat_ssl s JOIN pg_stat_activity a USING (pid)
WHERE a.backend_type = 'client backend' GROUP BY 1, 2;
```

`ssl`, `ssl_cert_file` and `ssl_key_file` are reloadable (`SELECT pg_reload_conf();`). libpq clients default to `sslmode=prefer`, so they upgrade on their next connection. Then require it (`hostssl` in `pg_hba.conf`, `sslmode=require` or `verify-full` in clients) once you see every client on TLS.

PostgreSQL 18 has `ssl_groups` (default `X25519:prime256v1`, reloadable). With OpenSSL >= 3.5 in the server image:

```
ssl_groups = 'X25519MLKEM768:X25519:prime256v1'
```
[tested: the setting and its default on PostgreSQL 18.2 / Debian 13 / OpenSSL 3.5.4; enabling it was not done on our production]

`pqc-check tls db.example.com:5432` uses Postgres STARTTLS. `FAIL (no TLS on this port)` means the server refused TLS.

PostgreSQL 17 and older offer one curve only (`ssl_ecdh_curve`, default `prime256v1`), so they stay `CLASSICAL` whatever OpenSSL is underneath. The hybrid needs PostgreSQL 18 for `ssl_groups`. [tested: PostgreSQL 14.12 with OpenSSL 3.0.11 took `prime256v1` and refused an X25519-only offer]

Turning TLS on without a restart, the way we did it on four production databases: put `server.crt` and `server.key` into the data directory (key `0600`, owned by the database user), `ALTER SYSTEM SET ssl = on; SELECT pg_reload_conf();`, then open a test connection with `sslmode=require` right away. If the test fails, `ALTER SYSTEM RESET ssl` and reload: a server left with `ssl = on` and a certificate it cannot load keeps running, but will not start after the next restart. [tested]

## OpenSSH

Check what you really negotiate:

```bash
ssh -v you@server true 2>&1 | grep 'kex: algorithm'
# mlkem768x25519-sha256 or sntrup761x25519-sha512 = post-quantum hybrid
```

- OpenSSH >= 9.0 negotiates `sntrup761x25519` by default when both ends support it. `mlkem768x25519-sha256` needs OpenSSH >= 9.9 on both ends and is the default from 10.0. [tested]
- **Trap:** OpenSSH older than 9.9 treats an unknown algorithm name as a fatal config error. `KexAlgorithms ^mlkem768x25519-sha256` in `~/.ssh/config` on Ubuntu 24.04 (9.6) gives `Bad SSH2 KexAlgorithms` and **ssh stops working**. In `sshd_config`, sshd will refuse to start after the next restart. Only add `mlkem768x25519-sha256` on 9.9+. [tested on 9.6]
- On 9.9+, put the hybrids first and keep the rest as fallback: `KexAlgorithms ^mlkem768x25519-sha256,sntrup761x25519-sha512@openssh.com`. [tested on 10.0]
- Before any `sshd_config` change: run `sshd -t`, keep your current session open, and log in from a second terminal before you close it.
- macOS clients: Apple's `/etc/ssh/crypto.conf` reportedly puts classical ECDH first, so a Mac can skip PQ even against a PQ server. Check with `ssh -v`. [reported]
- PQ *keys* (`ssh-mldsa44-ed25519`) need OpenSSH 10.6 on both ends. Keys made by 10.5 are reported to be rejected by 10.6, and no LTS distro ships 10.6 yet. Don't rotate production access to them until both ends are on the same stable release. [reported]
- Password login offered on an internet-facing SSH server is a bigger risk this week than quantum computers. `pqc-check ssh` flags it.

## Certificates

```bash
# certbot: switch an existing lineage to P-384 and keep it that way on future renewals
certbot renew --cert-name example.com --key-type ecdsa --elliptic-curve secp384r1 --force-renewal
```
[tested on ~30 lineages]

- `--reuse-key` lineages refuse to change the curve. Find them with `grep -l 'reuse_key = True' /etc/letsencrypt/renewal/*.conf` and check why the key is reused before you add `--new-key`. [tested]
- `--dry-run` uses the staging ACME account. If a renewal config was copied from another server and names an ACME account that does not exist locally, the dry run passes and the real renewal fails (`Account at ... does not exist`). Compare `account =` in `/etc/letsencrypt/renewal/*.conf` with `ls /etc/letsencrypt/accounts/acme-v02.api.letsencrypt.org/directory/`. [tested]
- Check deploy hooks before mass renewals: `ls /etc/letsencrypt/renewal-hooks/deploy/`. A hook that copies "the renewed cert" somewhere without checking which lineage it is will run once per lineage. [tested]
- Chrome's 2027-03-15 cut-off is about **CA** keys on P-256, not your leaf. Let's Encrypt's chains are P-384 (ECDSA) or RSA, so they are fine. Check other CAs with the `CA keys` column. [tested]
