# syntax=docker/dockerfile:1
FROM debian:bookworm-slim

ARG PHOENIXD_VERSION

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg unzip \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp
RUN curl -fsSLO "https://github.com/ACINQ/phoenixd/releases/download/${PHOENIXD_VERSION}/phoenixd-${PHOENIXD_VERSION#v}-linux-x64.zip" \
 && curl -fsSLO "https://github.com/ACINQ/phoenixd/releases/download/${PHOENIXD_VERSION}/SHA256SUMS.asc" \
 && curl -fsSL https://acinq.co/pgp/padioupm.asc | gpg --import \
 && gpg --verify SHA256SUMS.asc \
 && gpg -d SHA256SUMS.asc 2>/dev/null | sha256sum -c --ignore-missing \
 && unzip -q "phoenixd-${PHOENIXD_VERSION#v}-linux-x64.zip" \
 && mv "phoenixd-${PHOENIXD_VERSION#v}-linux-x64/phoenixd" /usr/local/bin/phoenixd \
 && chmod +x /usr/local/bin/phoenixd \
 && rm -rf /tmp/*

RUN useradd -m -u 1000 phoenix
USER phoenix
# phoenixd has no --datadir flag; the data dir (wallet seed, channel db) is
# set through the environment only.
ENV PHOENIX_DATADIR=/data
VOLUME /data
ENTRYPOINT ["phoenixd"]