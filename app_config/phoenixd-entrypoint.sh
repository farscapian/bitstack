#!/bin/sh
# phoenixd only speaks TLS to an Electrum server (--electrum-server has no
# plaintext mode) and electrs only speaks plain TCP. Terminate TLS on this
# container's loopback and forward to electrs over the stack network.
set -eu

socat \
  OPENSSL-LISTEN:50002,bind=127.0.0.1,reuseaddr,fork,cert=/etc/phoenixd-tls/cert.pem,key=/etc/phoenixd-tls/key.pem,verify=0 \
  TCP:electrs:50001 &

exec phoenixd --electrum-server=localhost:50002 "$@"
