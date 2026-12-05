# Probe image for pqc-check: OpenSSL 3.5 (ML-KEM) + OpenSSH 10 (mlkem768x25519) on a small base.
FROM alpine:3.22
RUN apk add --no-cache bash openssl openssh-client coreutils util-linux-misc findutils
LABEL org.opencontainers.image.title="pqc-check" org.opencontainers.image.description="Read-only post-quantum TLS/SSH probes"
ENTRYPOINT []
