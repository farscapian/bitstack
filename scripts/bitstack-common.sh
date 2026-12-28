#!/usr/bin/env bash
# bitstack-common.sh -- shared config and helpers for setup.sh and bitstack.sh.
#
# Sourced by both entry points; not meant to be executed directly. Callers must
# set BITSTACK_ROOT (the repo root; app_config/ under it holds the sibling
# Dockerfiles/conf, btc-stack.yml lives directly under it) before sourcing.
#
# shellcheck shell=bash

: "${BITSTACK_ROOT:?bitstack-common.sh: BITSTACK_ROOT must be set before sourcing}"

BITSTACK_NODE_USER="${BITSTACK_NODE_USER:-$(id -un)}"
BITSTACK_NODE_HOME="/home/${BITSTACK_NODE_USER}"
BITSTACK_BITCOIN_DIR="${BITSTACK_NODE_HOME}/.bitcoin"      # bind-mounted into containers
# electrs' index and the tor hidden-service key material -- host bind mounts
# (not docker volumes), so they're visible/backupable like ~/.bitcoin is.
BITSTACK_DATA_DIR="${BITSTACK_NODE_HOME}/.bitstack"
BITSTACK_ELECTRS_DB_DIR="${BITSTACK_DATA_DIR}/electrs-db"
BITSTACK_ONION_DIR="${BITSTACK_DATA_DIR}/onion"
BITSTACK_CLIGHTNING_DIR="${BITSTACK_DATA_DIR}/clightning"     # bind-mounted into the lightningd container
BITSTACK_PHOENIXD_DIR="${BITSTACK_NODE_HOME}/.phoenix"       # bind-mounted into the phoenixd container
BITSTACK_STACK_NAME="bitstack"
# 'bitstack clightning' deploys its own separate swarm stack (see
# cln-stack.yml) -- not part of BITSTACK_STACK_NAME -- so it starts only on
# that explicit command and 'bitstack clightning down' never touches
# bitcoind/electrs/tor.
BITSTACK_CLN_STACK_NAME="${BITSTACK_STACK_NAME}-cln"
# Likewise for 'bitstack phoenixd' (see phoenixd-stack.yml).
BITSTACK_PHOENIXD_STACK_NAME="${BITSTACK_STACK_NAME}-phoenixd"
BITSTACK_SPARROW_DIR="/opt/sparrow"
BITSTACK_BISQ_DIR="/opt/bisq"
# Canonical, independent-of-GitHub source for Bisq's release-signing public
# key (same reasoning as Sparrow's keybase.io fetch: verify against a key
# fetched somewhere other than the artifact host itself).
BITSTACK_BISQ_SIGNING_KEY_URL="https://bisq.network/pubkey/E222AA02.asc"
# Last-known onion hostname 'bitstack up'/'bitstack electrs show' queried
# from the running tor service. Lets 'bitstack sparrow' resolve an onion
# address on a client host that does not run the stack itself (copy this
# file there).
BITSTACK_ONION_FILE="${BITSTACK_ROOT}/.bitstack-onion"

# fallbacks used if the GitHub API is unreachable
BITSTACK_BITCOIN_FALLBACK="32.1"
BITSTACK_ELECTRS_FALLBACK="v0.12.1"
BITSTACK_SPARROW_FALLBACK="2.5.7"
BITSTACK_BISQ_FALLBACK="v1.10.13"
BITSTACK_CLIGHTNING_FALLBACK="v26.12.1"
BITSTACK_PHOENIXD_FALLBACK="v0.9.5"

# Appended to the local/phoenixd image tag -- bump by hand whenever
# phoenixd.Dockerfile or phoenixd-entrypoint.sh change, so an image already
# built for the same phoenixd version is not reused.
BITSTACK_PHOENIXD_IMAGE_REVISION="2"

# local/tor has no upstream release to track (tor.Dockerfile just installs the
# distro tor package) -- bump this by hand whenever tor.Dockerfile, torrc, or
# tor-entrypoint.sh change in a way that should invalidate the cached image,
# or to pick up a newer distro tor (it is passed as a build arg, so a bump
# also invalidates docker's cached apt layer).
BITSTACK_TOR_IMAGE_VERSION="3"

BITSTACK_SIBLINGS=(app_config/bitcoind.Dockerfile app_config/electrs.Dockerfile app_config/tor.Dockerfile app_config/torrc app_config/tor-entrypoint.sh btc-stack.yml app_config/bitcoin.conf app_config/sparrow-config.json)
# Checked only by 'bitstack clightning', not 'bitstack up' -- this stack has
# its own opt-in siblings list so the main stack's precondition never
# depends on files it doesn't use.
BITSTACK_CLN_SIBLINGS=(app_config/clightning.Dockerfile cln-stack.yml)
# Same, for 'bitstack phoenixd'.
# shellcheck disable=SC2034  # used by name in bitstack_require_siblings
BITSTACK_PHOENIXD_SIBLINGS=(app_config/phoenixd.Dockerfile app_config/phoenixd-entrypoint.sh phoenixd-stack.yml)

# Fail unless invoked as BITSTACK_NODE_USER (setup.sh still needs sudo for
# apt; docker itself is run bare, see bitstack_require_docker_group), but
# must not run as root itself -- matches the original deploy-bitcoin-node.sh
# guard. BITSTACK_NODE_USER defaults to the invoking user; set it explicitly
# to pin node ownership to a different account.
bitstack_require_node_user() {
  [[ "${BITSTACK_NODE_USER}" != "root" ]] || {
    err "Run this as a regular user (needs sudo), not as root."
  }
  [[ "$(id -un)" == "${BITSTACK_NODE_USER}" ]] || {
    err "Run this as ${BITSTACK_NODE_USER} (needs sudo), not as $(id -un)."
  }
}

# Fail with a copy-paste fix unless the current process actively belongs to
# the docker group -- every docker call in this codebase runs bare (no
# sudo), which needs it. Checked via 'id -nG' (the running process's actual
# group list), not /etc/group, so a membership 'setup.sh' just granted but
# this login session hasn't picked up yet (the kernel reads group
# membership at login) is still caught here instead of failing confusingly
# on the first docker call.
bitstack_require_docker_group() {
  id -nG "$(id -un)" | tr ' ' '\n' | grep -qx docker || {
    err "$(id -un) is not an active member of the docker group -- run 'newgrp docker', or log out and back in, then try again. (Run ./setup.sh first if you haven't.)"
  }
}

# $2 names the array of relative paths to check (default: BITSTACK_SIBLINGS)
# -- e.g. BITSTACK_CLN_SIBLINGS for 'bitstack clightning', which must not be
# required by 'bitstack up'.
bitstack_require_siblings() {
  local dir="$1" arr_name="${2:-BITSTACK_SIBLINGS}" f missing=()
  local -n arr_ref="${arr_name}"
  for f in "${arr_ref[@]}"; do
    [[ -f "${dir}/${f}" ]] || missing+=("$f")
  done
  ((${#missing[@]} == 0)) || {
    err "Missing required file(s) in ${dir}: ${missing[*]}"
  }
}

# Latest release tag from a GitHub repo, or a fallback if the API is unreachable.
bitstack_latest_tag() {
  local repo="$1" fallback="$2" tag
  tag="$(curl -fsSL "https://api.github.com/repos/${repo}/releases/latest" 2>/dev/null \
        | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' \
        | head -n1 | sed -E 's/.*"([^"]+)"$/\1/')" || true
  printf '%s' "${tag:-$fallback}"
}

bitstack_swarm_active() {
  docker info 2>/dev/null | grep -q 'Swarm: active'
}

bitstack_image_present() {
  docker image inspect "$1" >/dev/null 2>&1
}

# Build docker image tagged $1 by running the remaining arguments as the
# build command, unless that tag already exists locally -- 'bitstack up' is
# safe to re-run without re-building images it already built.
bitstack_ensure_image() {
  local tag="$1"; shift
  if bitstack_image_present "${tag}"; then
    info "Image ${tag} already present, skipping build"
    return 0
  fi
  info "Building image ${tag}"
  "$@"
}

# Image the deployed bitcoind service runs (e.g. local/bitcoind:32.1).
bitstack_bitcoind_image() {
  docker service inspect "${BITSTACK_STACK_NAME}_bitcoind" \
    --format '{{.Spec.TaskTemplate.ContainerSpec.Image}}'
}

# True if the host GUI app with launcher $1 needs no install or update from
# GitHub repo $2. The installed version is recorded in .bitstack-version
# beside bin/; an install without that file counts as outdated. An existing
# install is left alone when GitHub is unreachable or the app is running.
bitstack_app_current() {
  local exe="$1" repo="$2" latest installed="" version_file
  [[ -x "${exe}" ]] || return 1
  latest="$(bitstack_latest_tag "${repo}" "")"
  [[ -n "${latest}" ]] || return 0
  version_file="$(dirname "$(dirname "${exe}")")/.bitstack-version"
  if [[ -f "${version_file}" ]]; then installed="$(<"${version_file}")"; fi
  # current if the installed version sorts the same as or after the latest
  if [[ -n "${installed}" ]] \
      && [[ "$(printf '%s\n' "${installed}" "${latest}" | sort -V | tail -n1)" == "${installed}" ]]; then
    return 0
  fi
  if pgrep -f "^${exe}" >/dev/null; then
    warn "$(basename "${exe}") ${latest} is available -- close the app and re-run this command to update."
    return 0
  fi
  return 1
}

bitstack_stack_exists() {
  docker stack ls --format '{{.Name}}' 2>/dev/null | grep -qx "${BITSTACK_STACK_NAME}"
}

bitstack_cln_stack_exists() {
  docker stack ls --format '{{.Name}}' 2>/dev/null | grep -qx "${BITSTACK_CLN_STACK_NAME}"
}

bitstack_phoenixd_stack_exists() {
  docker stack ls --format '{{.Name}}' 2>/dev/null | grep -qx "${BITSTACK_PHOENIXD_STACK_NAME}"
}

# Container ID of the running bitcoind swarm task, or empty if none.
bitstack_bitcoind_container() {
  docker ps \
    --filter "label=com.docker.swarm.service.name=${BITSTACK_STACK_NAME}_bitcoind" \
    --filter "status=running" \
    --format '{{.ID}}' | head -n1
}

# Container ID of the running electrs swarm task, or empty if none.
bitstack_electrs_container() {
  docker ps \
    --filter "label=com.docker.swarm.service.name=${BITSTACK_STACK_NAME}_electrs" \
    --filter "status=running" \
    --format '{{.ID}}' | head -n1
}

# Container ID of the running lightningd swarm task, or empty if none.
bitstack_clightning_container() {
  docker ps \
    --filter "label=com.docker.swarm.service.name=${BITSTACK_CLN_STACK_NAME}_lightningd" \
    --filter "status=running" \
    --format '{{.ID}}' | head -n1
}

# Container ID of the running phoenixd swarm task, or empty if none.
bitstack_phoenixd_container() {
  docker ps \
    --filter "label=com.docker.swarm.service.name=${BITSTACK_PHOENIXD_STACK_NAME}_phoenixd" \
    --filter "status=running" \
    --format '{{.ID}}' | head -n1
}

# Container ID of the running tor swarm task, or empty if none.
bitstack_onion_container() {
  docker ps \
    --filter "label=com.docker.swarm.service.name=${BITSTACK_STACK_NAME}_tor" \
    --filter "status=running" \
    --format '{{.ID}}' | head -n1
}

# Onion hostname the tor service is currently publishing, or a nonzero return
# if the service isn't running or hasn't published a hidden service yet.
bitstack_onion_hostname() {
  local container
  container="$(bitstack_onion_container)"
  [[ -n "$container" ]] || return 1
  docker exec "$container" cat /var/lib/tor/hidden_service/hostname 2>/dev/null | tr -d '[:space:]'
}

# Poll for the onion hostname to appear -- first run generates a fresh
# hidden-service keypair and publishing the descriptor can take a while.
bitstack_wait_onion_hostname() {
  local timeout="${1:-30}" waited=0 host
  while true; do
    host="$(bitstack_onion_hostname 2>/dev/null || true)"
    if [[ -n "$host" ]]; then
      printf '%s' "$host"
      return 0
    fi
    ((waited >= timeout)) && return 1
    sleep 2
    ((waited += 2))
  done
}

# Poll for lightningd's RPC (via lightning-cli inside its container) to
# respond, and print that container's ID on success -- first run generates
# the node's HSM seed and derives its id, which can take a few seconds
# after the container itself starts.
bitstack_wait_clightning_rpc() {
  local timeout="${1:-60}" waited=0 container
  while true; do
    container="$(bitstack_clightning_container)"
    if [[ -n "$container" ]] \
        && docker exec "$container" lightning-cli --lightning-dir="${BITSTACK_CLIGHTNING_DIR}" getinfo >/dev/null 2>&1; then
      printf '%s' "$container"
      return 0
    fi
    ((waited >= timeout)) && return 1
    sleep 2
    ((waited += 2))
  done
}

# Poll for phoenixd's HTTP API (via phoenix-cli inside its container) to
# respond.
bitstack_wait_phoenixd_api() {
  local timeout="${1:-60}" waited=0 container
  while true; do
    container="$(bitstack_phoenixd_container)"
    if [[ -n "$container" ]] \
        && docker exec "$container" phoenix-cli getinfo >/dev/null 2>&1; then
      return 0
    fi
    ((waited >= timeout)) && return 1
    sleep 2
    ((waited += 2))
  done
}

# Resolve the onion hostname for a remote Sparrow connection: prefer a live
# query against a running tor service, falling back to the address
# 'bitstack up'/'bitstack electrs show' last cached to BITSTACK_ONION_FILE
# (e.g. on a client host that does not run the stack itself). Nonzero
# return if neither is available.
bitstack_resolve_onion_host() {
  local host
  host="$(bitstack_onion_hostname 2>/dev/null || true)"
  if [[ -z "$host" && -f "${BITSTACK_ONION_FILE}" ]]; then
    host="$(<"${BITSTACK_ONION_FILE}")"
  fi
  [[ -n "$host" ]] || return 1
  printf '%s' "$host"
}

# True if something is listening on the local electrs Electrum RPC port --
# i.e. electrs is co-resident with the caller, not just reachable remotely.
bitstack_electrs_local_reachable() {
  timeout 2 bash -c 'exec 3<>/dev/tcp/127.0.0.1/50001' 2>/dev/null
}

# Wait (best-effort) for every service in the stack's namespace to disappear
# after 'docker stack rm', so a caller that deletes volumes/data next does not
# race a still-terminating container.
bitstack_wait_stack_gone() {
  local timeout="${1:-120}" waited=0
  while docker service ls \
      --filter "label=com.docker.stack.namespace=${BITSTACK_STACK_NAME}" \
      --format '{{.Name}}' 2>/dev/null | grep -q .; do
    ((waited >= timeout)) && return 1
    sleep 2
    ((waited += 2))
  done
  return 0
}

# Same as bitstack_wait_stack_gone, for the separate 'bitstack clightning'
# stack namespace. No network-teardown counterpart is needed here -- unlike
# the main stack, cln-stack.yml joins the btc network as external rather
# than owning it, so tearing this stack down never deletes a network.
bitstack_wait_cln_stack_gone() {
  local timeout="${1:-120}" waited=0
  while docker service ls \
      --filter "label=com.docker.stack.namespace=${BITSTACK_CLN_STACK_NAME}" \
      --format '{{.Name}}' 2>/dev/null | grep -q .; do
    ((waited >= timeout)) && return 1
    sleep 2
    ((waited += 2))
  done
  return 0
}

# Wait for the phoenixd container itself to exit after 'docker stack rm'. The
# service disappears first, while its container may still be shutting down, and
# a second phoenixd must not start on the same wallet until it is gone.
bitstack_wait_phoenixd_gone() {
  local timeout="${1:-60}" waited=0
  while bitstack_phoenixd_stack_exists || [[ -n "$(bitstack_phoenixd_container)" ]]; do
    ((waited >= timeout)) && return 1
    sleep 1
    ((waited += 1))
  done
  return 0
}

# Wait (best-effort) for the stack's overlay network to fully disappear
# after 'docker stack rm'. Network teardown is asynchronous and can lag
# well behind 'docker stack rm' returning (unlike service removal, which
# bitstack_wait_stack_gone already covers) -- a caller that redeploys
# right after (e.g. 'bitstack restart') can otherwise race a
# still-tearing-down network and hit "network ... not found" from
# 'docker stack deploy'.
bitstack_wait_network_gone() {
  local timeout="${1:-60}" waited=0
  while docker network inspect "${BITSTACK_STACK_NAME}_btc" >/dev/null 2>&1; do
    ((waited >= timeout)) && return 1
    sleep 1
    ((waited += 1))
  done
  return 0
}

# Wait (best-effort) for a single service to have zero running tasks, after
# scaling it to 0 replicas -- so a caller that touches its volume next does
# not race a still-terminating container.
bitstack_wait_service_idle() {
  local service="$1" timeout="${2:-60}" waited=0
  while docker service ps "${service}" \
      --filter "desired-state=running" \
      --format '{{.ID}}' 2>/dev/null | grep -q .; do
    ((waited >= timeout)) && return 1
    sleep 1
    ((waited += 1))
  done
  return 0
}
