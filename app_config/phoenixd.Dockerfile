# syntax=docker/dockerfile:1
FROM debian:bookworm-slim

ARG PHOENIXD_VERSION

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg openssl socat unzip \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /tmp
RUN curl -fsSLO "https://github.com/ACINQ/phoenixd/releases/download/${PHOENIXD_VERSION}/phoenixd-${PHOENIXD_VERSION#v}-linux-x64.zip" \
 && curl -fsSLO "https://github.com/ACINQ/phoenixd/releases/download/${PHOENIXD_VERSION}/SHA256SUMS.asc" \
 && curl -fsSL https://acinq.co/pgp/padioupm.asc | gpg --import \
 && gpg --verify SHA256SUMS.asc \
 && gpg -d SHA256SUMS.asc 2>/dev/null | sha256sum -c --ignore-missing \
 && unzip -q "phoenixd-${PHOENIXD_VERSION#v}-linux-x64.zip" \
 && mv "phoenixd-${PHOENIXD_VERSION#v}-linux-x64/phoenixd" \
      "phoenixd-${PHOENIXD_VERSION#v}-linux-x64/phoenix-cli" /usr/local/bin/ \
 && chmod +x /usr/local/bin/phoenixd /usr/local/bin/phoenix-cli \
 && rm -rf /tmp/*

RUN useradd -m -u 1000 phoenix

# localhost certificate for the TLS proxy in phoenixd-entrypoint.sh. phoenixd
# validates certificates and rejects a self-signed CA certificate used as the
# server's own, so sign a leaf with a throwaway CA, trust that CA in this image
# only, and discard its key.
RUN mkdir /etc/phoenixd-tls && cd /etc/phoenixd-tls \
 && openssl req -x509 -newkey rsa:2048 -nodes -days 36500 \
      -subj "/CN=bitstack phoenixd local CA" -keyout /tmp/ca.key \
      -out /usr/local/share/ca-certificates/phoenixd-local-ca.crt \
 && openssl req -newkey rsa:2048 -nodes -subj /CN=localhost \
      -keyout key.pem -out /tmp/leaf.csr \
 && printf 'basicConstraints=CA:FALSE\nsubjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n' > /tmp/leaf.ext \
 && openssl x509 -req -in /tmp/leaf.csr -days 36500 -extfile /tmp/leaf.ext \
      -CA /usr/local/share/ca-certificates/phoenixd-local-ca.crt \
      -CAkey /tmp/ca.key -CAcreateserial -CAserial /tmp/ca.srl -out cert.pem \
 && chown phoenix key.pem \
 && update-ca-certificates \
 && rm -rf /tmp/*

COPY phoenixd-entrypoint.sh /usr/local/bin/phoenixd-entrypoint.sh
USER phoenix
# phoenixd has no --datadir flag; the data dir (wallet seed, channel db) is
# set through the environment only.
ENV PHOENIX_DATADIR=/data
VOLUME /data
ENTRYPOINT ["phoenixd-entrypoint.sh"]