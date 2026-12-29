#!/usr/bin/env bash
# bitstack.sh -- control the docker-swarm stacks in stacks/.
#
# See docs/help/bitstack.txt (or run 'bitstack'
# with no arguments) for the command catalog. First-time dependency install
# (docker itself, plus adding this user to the docker group) is ./setup.sh,
# not this script -- but initializing the single-node swarm is main()'s job
# here, on every invocation (idempotent), so setup.sh doesn't need a second
# docker-group-active login session just to do it. 'bitstack up' builds the
# local/bitcoind, local/electrs, and local/tor images itself, tagged by
# version, and skips the build once a tag already exists. 'bitstack sparrow'
# installs Sparrow (host GUI wallet) itself, on first run.
#
# Run as your regular login user, an active member of the docker group
# (see ./setup.sh) -- not root, and no sudo needed for docker itself.

set -euo pipefail

# readlink -f resolves the /usr/local/bin/bitstack symlink (see setup.sh) to
# this file's real location -- BASH_SOURCE alone would leave SCRIPT_DIR
# pointing at /usr/local/bin when invoked as the bare 'bitstack' command.
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
BITSTACK_ROOT="${SCRIPT_DIR}"

# shellcheck source=.agentstack/scripts/lib/cli-log.sh
source "${SCRIPT_DIR}/.agentstack/scripts/lib/cli-log.sh"
AGENTSTACK_CLI_LOG_PREFIX="bitstack"

info()  { _as_cli_info  "$@"; }
ok()    { _as_cli_ok    "$@"; }
warn()  { _as_cli_warn  "$@"; }
err()   { _as_cli_err   "$@"; exit 1; }
debug() { _as_cli_debug "$@"; }

# shellcheck source=scripts/bitstack-common.sh
source "${SCRIPT_DIR}/scripts/bitstack-common.sh"

HELP_DIR="${SCRIPT_DIR}/docs/help"

cat_help() {
  local file="${HELP_DIR}/$1"
  [[ -f "$file" ]] || err "bitstack: help file missing: ${file}"
  cat "$file"
}

# For commands that only support mainnet. $1 is the command's name.
bitstack_require_mainnet() {
  [[ "${BITSTACK_NETWORK}" == "mainnet" ]] \
    || err "bitstack $1 only supports mainnet, but ${BITSTACK_ENV_FILE} says ${BITSTACK_NETWORK}."
}

help_requested() { case "${1:-}" in help|-h|--help) return 0 ;; *) return 1 ;; esac; }

usage()       { cat_help bitstack.txt; }
help_up()     { cat_help bitstack-up.txt; }
help_down()   { cat_help bitstack-down.txt; }
help_restart() { cat_help bitstack-restart.txt; }
help_reset()  { cat_help bitstack-reset.txt; }
help_info()    { cat_help bitstack-info.txt; }
help_bitcoin_cli() { cat_help bitstack-bitcoin-cli.txt; }
help_bitcoind() { cat_help bitstack-bitcoind.txt; }
help_electrs() { cat_help bitstack-electrs.txt; }
help_sparrow() { cat_help bitstack-sparrow.txt; }
help_multisig() { cat_help bitstack-multisig.txt; }
help_bisq()    { cat_help bitstack-bisq.txt; }
help_phoenixd() { cat_help bitstack-phoenixd.txt; }
help_phoenix_cli() { cat_help bitstack-phoenix-cli.txt; }
help_clightning() { cat_help bitstack-clightning.txt; }
help_clightning_cli() { cat_help bitstack-clightning-cli.txt; }

bitstack_help_topic() {
  case "${1:-}" in
    ""|bitstack) usage ;;
    up)    help_up ;;
    down)  help_down ;;
    restart) help_restart ;;
    reset) help_reset ;;
    info)  help_info ;;
    bitcoin-cli) help_bitcoin_cli ;;
    bitcoind) help_bitcoind ;;
    electrs) help_electrs ;;
    sparrow) help_sparrow ;;
    multisig) help_multisig ;;
    bisq)  help_bisq ;;
    phoenixd) help_phoenixd ;;
    phoenix-cli) help_phoenix_cli ;;
    clightning) help_clightning ;;
    clightning-cli) help_clightning_cli ;;
    *) err "bitstack: unknown help topic: ${1} (try: bitstack help)" ;;
  esac
}

# The deploy functions below are idempotent: 'docker stack deploy' converges
# the running stack to match its file in stacks/ without discarding data.

# Builds local/tor if needed. The bitcoind and electrum stacks each run their
# own container from it.
bitstack_ensure_tor_image() {
  local tor_version="${BITSTACK_TOR_IMAGE_VERSION}"
  bitstack_ensure_image "local/tor:${tor_version}" \
    docker build --pull \
      --build-arg TOR_IMAGE_VERSION="${tor_version}" \
      -t "local/tor:${tor_version}" \
      -f "${SCRIPT_DIR}/app_config/tor.Dockerfile" "${SCRIPT_DIR}/app_config"
}

# Builds local/bitcoind and local/tor if needed and deploys stacks/bitcoind.yml.
bitstack_deploy_bitcoind() {
  bitstack_require_siblings "${SCRIPT_DIR}" BITSTACK_BITCOIND_SIBLINGS
  bitstack_require_network_match

  local node_uid node_gid
  node_uid="$(id -u "${BITSTACK_NODE_USER}")"
  node_gid="$(id -g "${BITSTACK_NODE_USER}")"

  local bitcoin_tag bitcoin_version
  bitcoin_tag="$(bitstack_latest_tag bitcoin/bitcoin "v${BITSTACK_BITCOIN_FALLBACK}")"
  bitcoin_version="${bitcoin_tag#v}"

  # --pull: build on the current base image, not a stale local copy.
  bitstack_ensure_image "local/bitcoind:${bitcoin_version}" \
    docker build --pull \
      --build-arg BITCOIN_VERSION="${bitcoin_version}" \
      --build-arg UID="${node_uid}" --build-arg GID="${node_gid}" \
      -t "local/bitcoind:${bitcoin_version}" \
      -f "${SCRIPT_DIR}/app_config/bitcoind.Dockerfile" "${SCRIPT_DIR}/app_config"

  bitstack_ensure_tor_image

  info "Preparing ${BITSTACK_BITCOIN_DIR}"
  mkdir -p "${BITSTACK_BITCOIN_DIR}"
  chown "${node_uid}:${node_gid}" "${BITSTACK_BITCOIN_DIR}"
  if [[ ! -f "${BITSTACK_BITCOIN_DIR}/bitcoin.conf" ]]; then
    install -o "${node_uid}" -g "${node_gid}" -m 0644 \
      "${SCRIPT_DIR}/app_config/bitcoin.conf" "${BITSTACK_BITCOIN_DIR}/bitcoin.conf"
  fi

  info "Deploying stack '${BITSTACK_STACK_NAME}' (bitcoind ${bitcoin_version}, tor) on ${BITSTACK_NETWORK}"
  BITCOIN_VERSION="${bitcoin_version}" \
    TOR_VERSION="${BITSTACK_TOR_IMAGE_VERSION}" \
    BITCOIN_DIR="${BITSTACK_BITCOIN_DIR}" \
    BITCOIN_CHAIN="${BITSTACK_CHAIN}" \
    P2P_PORT="${BITSTACK_P2P_PORT}" \
    docker stack deploy --resolve-image never \
    -c "${SCRIPT_DIR}/stacks/bitcoind.yml" "${BITSTACK_STACK_NAME}"

  ok "Stack '${BITSTACK_STACK_NAME}' deployed."
  cat <<INFO

Stack:    docker stack services ${BITSTACK_STACK_NAME}
Logs:     bitstack bitcoind logs -f
          docker service logs -f ${BITSTACK_STACK_NAME}_bitcoind-tor
Status:   bitstack info

INFO
}

# electrs and tor used to be part of the bitcoind stack. Remove them from a
# deployment that still has them there: they would hold port 50001, the index,
# and the onion key that stacks/electrum.yml uses. bitcoind keeps running.
bitstack_remove_combined_electrum() {
  local service old=()
  for service in electrs tor; do
    docker service inspect "${BITSTACK_STACK_NAME}_${service}" >/dev/null 2>&1 || continue
    old+=("${service}")
  done
  (( ${#old[@]} > 0 )) || return 0

  info "Removing ${old[*]} from stack '${BITSTACK_STACK_NAME}' (now in stack '${BITSTACK_ELECTRUM_STACK_NAME}')"
  docker service rm "${old[@]/#/${BITSTACK_STACK_NAME}_}" >/dev/null
  local waited=0
  for service in "${old[@]}"; do
    while [[ -n "$(bitstack_service_container "${BITSTACK_STACK_NAME}" "${service}")" ]]; do
      (( waited < 60 )) || err "Timed out waiting for the old ${service} container to stop -- check 'docker ps', then try again."
      sleep 1
      (( waited += 1 ))
    done
  done
}

# Builds local/electrs and local/tor if needed and deploys stacks/electrum.yml
# on the bitcoind stack's overlay network. Callers must have deployed that stack.
bitstack_deploy_electrum() {
  bitstack_require_siblings "${SCRIPT_DIR}" BITSTACK_ELECTRUM_SIBLINGS
  bitstack_require_network_match

  local node_uid node_gid
  node_uid="$(id -u "${BITSTACK_NODE_USER}")"
  node_gid="$(id -g "${BITSTACK_NODE_USER}")"

  local electrs_version tor_version
  electrs_version="$(bitstack_latest_tag romanz/electrs "${BITSTACK_ELECTRS_FALLBACK}")"
  tor_version="${BITSTACK_TOR_IMAGE_VERSION}"

  bitstack_ensure_image "local/electrs:${electrs_version}" \
    docker build --pull \
      --build-arg ELECTRS_VERSION="${electrs_version}" \
      --build-arg UID="${node_uid}" --build-arg GID="${node_gid}" \
      -t "local/electrs:${electrs_version}" \
      -f "${SCRIPT_DIR}/app_config/electrs.Dockerfile" "${SCRIPT_DIR}/app_config"

  bitstack_ensure_tor_image

  # Host bind mounts, not docker volumes, for electrs' index and the tor
  # hidden-service key material -- pre-created and owned by the node user
  # (matching electrs' in-container UID, set via build args above) so
  # electrs can write to its bind mount same as it could a fresh volume.
  # tor's entrypoint re-chowns its own mount to debian-tor on every start
  # regardless (see tor-entrypoint.sh), so this ownership is only a
  # starting point for that one, not load-bearing.
  info "Preparing ${BITSTACK_ELECTRS_DB_DIR} and ${BITSTACK_ONION_DIR}"
  mkdir -p "${BITSTACK_ELECTRS_DB_DIR}" "${BITSTACK_ONION_DIR}"
  chown "${node_uid}:${node_gid}" "${BITSTACK_ELECTRS_DB_DIR}" "${BITSTACK_ONION_DIR}"

  bitstack_remove_combined_electrum

  info "Deploying stack '${BITSTACK_ELECTRUM_STACK_NAME}' (electrs ${electrs_version}, tor)"
  ELECTRS_VERSION="${electrs_version}" \
    TOR_VERSION="${tor_version}" \
    BITCOIN_DIR="${BITSTACK_BITCOIN_DIR}" \
    ELECTRS_DB_DIR="${BITSTACK_ELECTRS_DB_DIR}" \
    ONION_DIR="${BITSTACK_ONION_DIR}" \
    DAEMON_NETWORK="${BITSTACK_DAEMON_NETWORK}" \
    BTC_NETWORK_NAME="${BITSTACK_NETWORK_NAME}" \
    docker stack deploy --resolve-image never \
    -c "${SCRIPT_DIR}/stacks/electrum.yml" "${BITSTACK_ELECTRUM_STACK_NAME}"

  ok "Stack '${BITSTACK_ELECTRUM_STACK_NAME}' deployed."

  info "Waiting for the Tor hidden service to publish (first run generates a key; can take up to a minute)"
  # The onion address is sensitive: cache it for 'bitstack sparrow', but never
  # print it here -- 'bitstack electrs show' is the explicit way to see it.
  local onion_host="" onion_line
  if onion_host="$(bitstack_wait_onion_hostname 60)"; then
    printf '%s\n' "${onion_host}" > "${BITSTACK_ONION_FILE}"
    onion_line="published -- run 'bitstack electrs show' to print the address"
  else
    warn "Tor hidden service not ready yet -- check: docker service logs -f ${BITSTACK_ELECTRUM_STACK_NAME}_tor"
    onion_line="pending -- run 'bitstack electrs show' once the tor service is up"
  fi

  cat <<INFO

Stack:    docker stack services ${BITSTACK_ELECTRUM_STACK_NAME}
Logs:     bitstack electrs logs -f
          docker service logs -f ${BITSTACK_ELECTRUM_STACK_NAME}_tor
Electrum: tcp://127.0.0.1:50001  (Private Electrum, SSL off)
Onion:    ${onion_line}
Wallet:   bitstack sparrow   (installs Sparrow on first run; auto: local when co-resident with electrs, else onion)

INFO
}

# Start a dependency of $1 (the name to show) if it is not running. One that is
# running is left alone, so that starting a service never upgrades or restarts
# another. Do not call these in an if, && or ||: that turns off 'set -e' inside
# them, and a failed build would be ignored.
bitstack_ensure_bitcoind() {
  [[ -z "$(bitstack_bitcoind_container)" ]] || return 0
  info "$1 needs bitcoind, which is not running -- starting it"
  bitstack_deploy_bitcoind
}

bitstack_ensure_electrs() {
  [[ -z "$(bitstack_electrs_container)" ]] || return 0
  info "$1 needs electrs, which is not running -- starting it"
  bitstack_deploy_electrum
}

# Deploys the bitcoind and electrum stacks. clightning and phoenixd have their
# own commands and are never started from here.
cmd_up() {
  help_requested "${1:-}" && { help_up; return 0; }
  (( $# == 0 )) || err "bitstack up: unexpected argument: $1 (see: bitstack up help)"

  bitstack_require_node_user
  bitstack_deploy_bitcoind
  bitstack_deploy_electrum
}

# Swarm refuses to remove the shared network while a stack is attached to it,
# which would fail 'docker stack rm' halfway through. Takes the names of the
# commands whose stacks to check.
bitstack_require_network_unused() {
  bitstack_stack_exists "${BITSTACK_STACK_NAME}" || return 0
  local command stack
  for command in "$@"; do
    case "$command" in
      electrs)    stack="${BITSTACK_ELECTRUM_STACK_NAME}" ;;
      clightning) stack="${BITSTACK_CLN_STACK_NAME}" ;;
      phoenixd)   stack="${BITSTACK_PHOENIXD_STACK_NAME}" ;;
    esac
    ! bitstack_stack_exists "$stack" \
      || err "${command} is using bitcoind's network -- run 'bitstack ${command} down' first."
  done
}

# Stops stack $1. Idempotent: fine to call when it is not up.
bitstack_remove_stack() {
  local stack="$1"
  if ! bitstack_stack_exists "$stack"; then
    info "Stack '${stack}' is not running."
    return 0
  fi
  info "Stopping stack '${stack}'"
  docker stack rm "$stack"
  bitstack_wait_stack_gone "$stack" 120 \
    || err "Timed out waiting for stack '${stack}' to stop -- check 'docker ps', then try again."
}

bitstack_remove_electrum() {
  bitstack_remove_combined_electrum
  bitstack_remove_stack "${BITSTACK_ELECTRUM_STACK_NAME}"
}

# Callers must have run bitstack_require_network_unused.
bitstack_remove_bitcoind() {
  bitstack_remove_stack "${BITSTACK_STACK_NAME}"
  # Network teardown lags service removal -- redeploying (e.g. 'bitstack
  # restart') before it finishes can race 'docker stack deploy' and fail
  # with "network ... not found" (see bitstack_wait_network_gone).
  bitstack_wait_network_gone 60 \
    || warn "Timed out waiting for the '${BITSTACK_NETWORK_NAME}' network to fully terminate; check: docker network ls"
}

# Stops what 'bitstack up' deploys. Shared by cmd_down, cmd_restart and
# cmd_reset. Checks first, so that a refusal leaves everything running.
bitstack_do_down() {
  bitstack_require_network_unused clightning phoenixd
  bitstack_remove_electrum
  bitstack_remove_bitcoind
}

# Stops every bitstack stack, dependents first: phoenixd needs electrs, and
# everything needs bitcoind and its network.
cmd_down() {
  help_requested "${1:-}" && { help_down; return 0; }
  (( $# == 0 )) || err "bitstack down: unexpected argument: $1 (see: bitstack down help)"

  bitstack_require_node_user
  bitstack_remove_stack "${BITSTACK_PHOENIXD_STACK_NAME}"
  bitstack_remove_stack "${BITSTACK_CLN_STACK_NAME}"
  bitstack_do_down
  ok "All bitstack stacks stopped. Node and wallet data was left in place."
}

# Stops and redeploys what 'bitstack up' deploys; node data is left in place.
# Not cmd_down: that would also stop clightning and phoenixd, which cmd_up does
# not start again. bitstack_do_down refuses while either is up.
cmd_restart() {
  help_requested "${1:-}" && { help_restart; return 0; }
  (( $# == 0 )) || err "bitstack restart: unexpected argument: $1 (see: bitstack restart help)"

  bitstack_require_node_user
  bitstack_do_down
  cmd_up
}

# TWO interactive confirmations gate deleting blocks/chainstate/wallets: a
# yes/no prompt naming exactly what is about to be lost, then typing the
# literal word RESET. -f/--force bypasses both for scripted use.
bitstack_confirm_reset() {
  local dir="$1" force="$2"
  local -a sensitive=()
  [[ -d "${dir}/blocks" ]]     && sensitive+=("blocks/")
  [[ -d "${dir}/chainstate" ]] && sensitive+=("chainstate/")
  [[ -d "${dir}/wallets" ]]    && sensitive+=("wallets/")

  (( force == 1 )) && return 0

  warn "This will permanently delete everything under ${dir} (${BITSTACK_NETWORK})."
  if (( ${#sensitive[@]} > 0 )); then
    warn "That includes: ${sensitive[*]}"
    for d in "${sensitive[@]}"; do
      [[ "$d" == "wallets/" ]] || continue
      warn "wallets/ is present -- if it holds an unbacked wallet, any funds in it become UNRECOVERABLE."
    done
    warn "Losing blocks/ and chainstate/ means a full re-sync (hours to days) after the next 'bitstack up'."
  fi

  local reply
  read -r -p "Confirmation 1/2 -- delete ${dir} and all node data? [y/N] " reply </dev/tty
  case "${reply,,}" in y|yes) ;; *) info "Aborted; nothing deleted."; return 1 ;; esac

  read -r -p "Confirmation 2/2 -- type RESET to permanently delete this data: " reply </dev/tty
  [[ "$reply" == "RESET" ]] || { info "Aborted; nothing deleted."; return 1; }
}

cmd_reset() {
  local force=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_reset; return 0 ;;
      -f|--force) force=1; shift ;;
      *) err "bitstack reset: unexpected argument: $1 (see: bitstack reset help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_require_network_match
  bitstack_do_down

  if [[ -d "${BITSTACK_ELECTRS_DB_DIR}" ]]; then
    info "Removing ${BITSTACK_ELECTRS_DB_DIR}"
    rm -rf "${BITSTACK_ELECTRS_DB_DIR}"
  fi

  if [[ ! -d "${BITSTACK_BITCOIN_DIR}" ]] || [[ -z "$(ls -A "${BITSTACK_BITCOIN_DIR}" 2>/dev/null)" ]]; then
    info "Nothing to reset under ${BITSTACK_BITCOIN_DIR}."
    return 0
  fi

  bitstack_confirm_reset "${BITSTACK_BITCOIN_DIR}" "${force}" || exit 0

  info "Deleting ${BITSTACK_BITCOIN_DIR}"
  find "${BITSTACK_BITCOIN_DIR}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +

  ok "Reset complete. Run 'bitstack up' to redeploy a fresh node."
}

# Passthrough wrapper: forwards every argument verbatim to bitcoin-cli inside
# the running bitcoind container. Deliberately does NOT intercept "help" as a
# bitstack help topic here (unlike the other cmd_* functions) because
# bitcoin-cli has its own 'help' RPC (lists/describes RPC commands) -- 'bitstack
# bitcoin-cli help getblockchaininfo' must reach bitcoin-cli unchanged. Use
# 'bitstack help bitcoin-cli' for this wrapper's own help instead.
#
# stdout is captured (not streamed) so it can be checked for valid JSON and
# reformatted with 'jq .' when it is -- not every bitcoin-cli output is JSON
# (e.g. 'help' is plain text, and scalar string results like a block hash
# print unquoted, so they aren't valid JSON on their own), so anything that
# fails 'jq empty' is printed exactly as bitcoin-cli produced it. Only stdout
# goes through this check; stderr (RPC errors, connection failures) streams
# straight through untouched. No -t/tty flag: with stdout captured for the
# jq check, docker exec is never attached to a real terminal to allocate one
# for, only -i for stdin passthrough (e.g. 'bitcoin-cli -stdin').
cmd_bitcoin_cli() {
  bitstack_require_node_user
  bitstack_stack_exists "${BITSTACK_STACK_NAME}" || err "Stack '${BITSTACK_STACK_NAME}' is not running -- run 'bitstack up' first."
  bitstack_require_network_match
  command -v jq >/dev/null 2>&1 || err "jq is required to format bitcoin-cli's JSON output -- run ./setup.sh first."

  local container
  container="$(bitstack_bitcoind_container)"
  [[ -n "$container" ]] \
    || err "bitcoind container not found (stack up but service not ready?) -- check: docker service ps ${BITSTACK_STACK_NAME}_bitcoind"

  local out status
  if out="$(docker exec -i "$container" bitcoin-cli -chain="${BITSTACK_CHAIN}" -datadir="${BITSTACK_BITCOIN_DIR}" "$@")"; then
    status=0
  else
    status=$?
  fi

  if [[ -n "$out" ]] && jq empty <<<"${out}" >/dev/null 2>&1; then
    jq . <<<"${out}"
  else
    printf '%s\n' "${out}"
  fi

  return "${status}"
}

bitstack_info_row() { printf '  %-13s %s\n' "$1" "$2"; }

# $1 of $2 as a percentage, truncated (not rounded) so an unfinished sync
# never reads 100.00%.
bitstack_info_percent() {
  awk -v a="$1" -v b="$2" 'BEGIN { p = (b > 0) ? a * 100 / b : 0; printf "%.2f%%", int(p * 100) / 100 }'
}

# Seconds as a short duration, e.g. 3d 4h / 4h 12m / 12m.
bitstack_info_duration() {
  local s="$1"
  (( s >= 0 )) || s=0
  if (( s >= 86400 )); then printf '%dd %dh' $((s / 86400)) $((s % 86400 / 3600))
  elif (( s >= 3600 )); then printf '%dh %dm' $((s / 3600)) $((s % 3600 / 60))
  else printf '%dm' $((s / 60)); fi
}

# One RPC against bitcoind container $1. The client timeout keeps
# 'bitstack info' responsive while bitcoind is busy validating.
bitstack_info_rpc() {
  local container="$1"; shift
  docker exec "$container" bitcoin-cli -chain="${BITSTACK_CHAIN}" -datadir="${BITSTACK_BITCOIN_DIR}" -rpcclienttimeout=15 "$@" 2>&1
}

# Prints the bitcoind section. Sets INFO_BLOCKS to the validated height and
# INFO_SYNCED to 1 once caught up; leaves them empty/0 if RPC is unavailable.
bitstack_info_bitcoind() {
  INFO_BLOCKS="" INFO_SYNCED=0
  printf 'bitcoind\n'

  local container chain net mempool uptime
  container="$(bitstack_bitcoind_container)"
  if [[ -z "$container" ]]; then
    bitstack_info_row Status "not running (check: docker service ps ${BITSTACK_STACK_NAME}_bitcoind)"
    return 0
  fi
  if ! chain="$(bitstack_info_rpc "$container" getblockchaininfo)" \
      || ! net="$(bitstack_info_rpc "$container" getnetworkinfo)" \
      || ! mempool="$(bitstack_info_rpc "$container" getmempoolinfo)" \
      || ! uptime="$(bitstack_info_rpc "$container" uptime)"; then
    # During startup the last line is the warmup stage, e.g. "Verifying blocks..."
    bitstack_info_row Status "not ready: $(tail -n1 <<<"${mempool:-${net:-$chain}}")"
    return 0
  fi

  local headers ibd progress tip_time disk pruned version peers_in peers_out txs vbytes warnings
  IFS=$'\t' read -r INFO_BLOCKS headers ibd progress tip_time disk pruned < <(jq -r \
    '[.blocks, .headers, .initialblockdownload, .verificationprogress, .time, .size_on_disk, .pruned] | @tsv' <<<"$chain")
  IFS=$'\t' read -r version peers_in peers_out < <(jq -r \
    '[(.subversion | gsub("/"; "")), .connections_in, .connections_out] | @tsv' <<<"$net")
  IFS=$'\t' read -r txs vbytes < <(jq -r '[.size, .bytes] | @tsv' <<<"$mempool")

  bitstack_info_row Network "${BITSTACK_NETWORK}"
  bitstack_info_row Status "running, up $(bitstack_info_duration "$uptime") (${version})"
  if [[ "$ibd" == false ]] && (( INFO_BLOCKS >= headers )); then
    INFO_SYNCED=1
    bitstack_info_row Validation "100% (synced)"
  else
    bitstack_info_row Validation "$(bitstack_info_percent "$progress" 1) (syncing, $((headers - INFO_BLOCKS)) blocks behind known headers)"
  fi
  bitstack_info_row Blocks "${INFO_BLOCKS} / ${headers}"
  bitstack_info_row "Latest block" "$(bitstack_info_duration $(($(date +%s) - tip_time))) ago"
  bitstack_info_row Connections "$((peers_in + peers_out)) (${peers_in} in, ${peers_out} out)"
  bitstack_info_row Mempool "${txs} transactions, $(awk -v b="$vbytes" 'BEGIN { printf "%.1f", b / 1e6 }') vMB"
  bitstack_info_row "Disk usage" "$(awk -v b="$disk" 'BEGIN { printf "%.1f", b / 1e9 }') GB$([[ "$pruned" == false ]] || printf ' (pruned)')"

  # An array since Core 28, a plain string before that.
  while IFS= read -r warnings; do
    [[ -z "$warnings" ]] || bitstack_info_row Warning "$warnings"
  done < <(jq -r '.warnings | if type == "array" then .[] else . // "" end' <<<"$net")
}

# Indexed height as reported over the Electrum protocol; nonzero if electrs
# does not answer promptly (it only serves requests between index batches).
bitstack_info_electrum_height() {
  # shellcheck disable=SC2016  # expanded by the inner bash
  timeout 5 bash -c '
    exec 3<>/dev/tcp/127.0.0.1/50001 || exit 1
    printf "%s\n" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"blockchain.headers.subscribe\",\"params\":[]}" >&3
    IFS= read -r line <&3 && printf "%s\n" "$line"
  ' 2>/dev/null | jq -er '.result.height' 2>/dev/null
}

# Prints the electrs section; relies on INFO_BLOCKS/INFO_SYNCED from
# bitstack_info_bitcoind. Reads progress from the log first and only then
# asks over the Electrum port: electrs 0.12 unwraps its tip header when
# answering, so a request queued before anything is indexed could crash it.
bitstack_info_electrs() {
  printf '\nelectrs\n'

  local container last height=""
  container="$(bitstack_electrs_container)"
  if [[ -z "$container" ]]; then
    bitstack_info_row Status "not running (start: bitstack electrs up; check: docker service ps ${BITSTACK_ELECTRUM_STACK_NAME}_electrs)"
    return 0
  fi
  bitstack_info_row Status "running"

  last="$(docker logs --tail 1000 "$container" 2>&1 \
    | grep -oE 'height=[0-9]+: indexed|waiting for [0-9]+ blocks to download' | tail -n1 || true)"
  if [[ "$last" == height=* ]]; then
    height="${last#height=}"
    height="${height%%:*}"
  elif [[ -z "$last" ]] && (( INFO_SYNCED )); then
    height="$(bitstack_info_electrum_height || true)"
  fi

  if [[ -z "$height" ]]; then
    if (( INFO_SYNCED )); then
      bitstack_info_row Indexing "no progress reported yet (check: bitstack electrs logs)"
    else
      bitstack_info_row Indexing "waiting for bitcoind to sync"
    fi
  elif [[ -z "$INFO_BLOCKS" ]]; then
    bitstack_info_row Indexing "block ${height} (bitcoind height unknown)"
  elif (( height >= INFO_BLOCKS )); then
    bitstack_info_row Indexing "100% (block ${height})"
  else
    bitstack_info_row Indexing "$(bitstack_info_percent "$height" "$INFO_BLOCKS") (block ${height} / ${INFO_BLOCKS})"
  fi
}

# Never prints the onion address itself -- see cmd_electrs_show.
bitstack_info_tor() {
  printf '\ntor\n'
  if [[ -z "$(bitstack_onion_container)" ]]; then
    bitstack_info_row Status "not running (start: bitstack electrs up; check: docker service ps ${BITSTACK_ELECTRUM_STACK_NAME}_tor)"
    return 0
  fi
  bitstack_info_row Status "running"
  if [[ -n "$(bitstack_onion_hostname || true)" ]]; then
    bitstack_info_row Onion "configured (address: bitstack electrs show)"
  else
    bitstack_info_row Onion "not created yet"
  fi
}

cmd_info() {
  help_requested "${1:-}" && { help_info; return 0; }
  (( $# == 0 )) || err "bitstack info: unexpected argument: $1 (see: bitstack info help)"

  bitstack_require_node_user
  bitstack_stack_exists "${BITSTACK_STACK_NAME}" || err "Stack '${BITSTACK_STACK_NAME}' is not running -- run 'bitstack up' first."
  bitstack_require_network_match
  command -v jq >/dev/null 2>&1 || err "jq is required to read node status -- run ./setup.sh first."

  local INFO_BLOCKS INFO_SYNCED
  bitstack_info_bitcoind
  bitstack_info_electrs
  bitstack_info_tor
}

# Prints (or, if $3 is 1, streams) the logs of service $2 in stack $1. $4 is
# the command that deploys it.
bitstack_service_logs() {
  local stack="$1" service="$2" follow="$3" deploy="$4" opts=()
  bitstack_stack_exists "$stack" || err "Stack '${stack}' is not running -- run '${deploy}' first."
  (( ! follow )) || opts=(-f)
  docker service logs "${opts[@]}" "${stack}_${service}"
}

cmd_bitcoind_up() {
  help_requested "${1:-}" && { help_bitcoind; return 0; }
  (( $# == 0 )) || err "bitstack bitcoind up: unexpected argument: $1 (see: bitstack bitcoind help)"

  bitstack_require_node_user
  bitstack_deploy_bitcoind
}

cmd_bitcoind_down() {
  help_requested "${1:-}" && { help_bitcoind; return 0; }
  (( $# == 0 )) || err "bitstack bitcoind down: unexpected argument: $1 (see: bitstack bitcoind help)"

  bitstack_require_node_user
  bitstack_require_network_unused electrs clightning phoenixd
  bitstack_remove_bitcoind
  ok "Stack '${BITSTACK_STACK_NAME}' stopped. Node data under ${BITSTACK_BITCOIN_DIR} was left in place."
}

cmd_bitcoind_restart() {
  help_requested "${1:-}" && { help_bitcoind; return 0; }
  (( $# == 0 )) || err "bitstack bitcoind restart: unexpected argument: $1 (see: bitstack bitcoind help)"

  cmd_bitcoind_down
  cmd_bitcoind_up
}

cmd_bitcoind_logs() {
  local follow=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_bitcoind; return 0 ;;
      -f|--follow) follow=1; shift ;;
      *) err "bitstack bitcoind logs: unexpected argument: $1 (see: bitstack bitcoind help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_service_logs "${BITSTACK_STACK_NAME}" bitcoind "${follow}" "bitstack bitcoind up"
}

cmd_bitcoind_config() {
  help_requested "${1:-}" && { help_bitcoind; return 0; }
  (( $# == 0 )) || err "bitstack bitcoind config: unexpected argument: $1 (see: bitstack bitcoind help)"

  bitstack_require_node_user
  [[ -f "${BITSTACK_BITCOIN_DIR}/bitcoin.conf" ]] \
    || err "No bitcoin.conf found at ${BITSTACK_BITCOIN_DIR}/bitcoin.conf -- run 'bitstack up' first."
  cat "${BITSTACK_BITCOIN_DIR}/bitcoin.conf"
}

cmd_bitcoind() {
  case "${1:-}" in
    ""|help|-h|--help) help_bitcoind; return 0 ;;
    up)     shift; cmd_bitcoind_up "$@" ;;
    down)   shift; cmd_bitcoind_down "$@" ;;
    restart) shift; cmd_bitcoind_restart "$@" ;;
    logs)   shift; cmd_bitcoind_logs "$@" ;;
    config) shift; cmd_bitcoind_config "$@" ;;
    *) err "bitstack bitcoind: unknown subcommand: $1 (see: bitstack bitcoind help)" ;;
  esac
}

# Common precondition for 'bitstack electrs rotate-onion'/'set key': the stack
# must be running, and specifically the tor image their helper container
# reuses to touch ~/.bitstack/onion must already exist locally.
bitstack_electrs_require_stack() {
  bitstack_require_node_user
  bitstack_require_network_match
  bitstack_stack_exists "${BITSTACK_ELECTRUM_STACK_NAME}" || err "Stack '${BITSTACK_ELECTRUM_STACK_NAME}' is not running -- run 'bitstack up' first."
  bitstack_image_present "local/tor:${BITSTACK_TOR_IMAGE_VERSION}" \
    || err "local/tor:${BITSTACK_TOR_IMAGE_VERSION} image not found -- run 'bitstack up' first."
}

# Wipes ~/.bitstack/onion so Tor generates a brand-new v3 onion address on
# next start. Run only while the tor service has zero replicas (see
# bitstack_electrs_rekey) -- it isn't safe to yank key material out from
# under a running Tor.
bitstack_electrs_wipe_hs() {
  docker run --rm --entrypoint sh \
    -v "${BITSTACK_ONION_DIR}:/hs" \
    "local/tor:${BITSTACK_TOR_IMAGE_VERSION}" \
    -c 'find /hs -mindepth 1 -delete'
}

# Writes $1 -- a Tor v3 onion service private key, either the
# "ED25519-V3:<base64>" form (as used by Tor's ADD_ONION control command
# and most vanity-address generators) or the bare base64 of the same 64
# raw bytes -- as the hidden service's secret key, replacing whatever was
# there. Only the secret key file is written; Tor derives the matching
# public key and .onion hostname from it itself on next start -- the same
# code path it uses to derive them for a freshly *generated* secret, so
# there is no need to compute or supply those separately here. Run only
# while the tor service has zero replicas (see bitstack_electrs_rekey).
bitstack_electrs_write_key() {
  local key="$1" b64="$1"
  [[ "$key" == ED25519-V3:* ]] && b64="${key#ED25519-V3:}"

  local tmp
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '${tmp}'" RETURN

  # 32-byte Tor key-file header, then the 64 raw expanded-secret-key bytes
  printf '== ed25519v1-secret: type0 ==\0\0\0' > "${tmp}/hs_ed25519_secret_key"
  printf '%s' "${b64}" | base64 -d >> "${tmp}/hs_ed25519_secret_key" 2>/dev/null \
    || err "bitstack electrs set key: not valid base64"
  chmod 600 "${tmp}/hs_ed25519_secret_key"

  local size
  size="$(stat -c%s "${tmp}/hs_ed25519_secret_key")"
  (( size == 96 )) \
    || err "bitstack electrs set key: expected a 64-byte private key, got $((size - 32)) bytes after base64 decoding -- pass the ED25519-V3:<base64> form of a Tor v3 onion service private key"

  docker run --rm --entrypoint sh \
    -v "${BITSTACK_ONION_DIR}:/hs" \
    -v "${tmp}:/src:ro" \
    "local/tor:${BITSTACK_TOR_IMAGE_VERSION}" \
    -c 'find /hs -mindepth 1 -delete && cp /src/hs_ed25519_secret_key /hs/hs_ed25519_secret_key && chmod 600 /hs/hs_ed25519_secret_key'
}

# Scales the tor service to 0, waits for it to actually stop (so nothing
# else has ~/.bitstack/onion open), runs $1 (a bitstack_electrs_*
# mutator, plus any further args) against it, then scales tor back to 1
# and waits for the (new) onion address, caching it to BITSTACK_ONION_FILE
# like 'bitstack up'/'bitstack electrs show' do. Never
# prints the address (sensitive) -- 'bitstack electrs show' does that.
# Shared by 'bitstack electrs rotate-onion' and 'bitstack electrs set key'.
# Callers must have already run bitstack_electrs_require_stack.
bitstack_electrs_rekey() {
  local mutator="$1"; shift

  info "Stopping tor service"
  docker service scale "${BITSTACK_ELECTRUM_STACK_NAME}_tor=0" >/dev/null
  bitstack_wait_service_idle "${BITSTACK_ELECTRUM_STACK_NAME}_tor" 60 \
    || err "Timed out waiting for the tor service to stop -- check: docker service ps ${BITSTACK_ELECTRUM_STACK_NAME}_tor"

  "$mutator" "$@"

  info "Restarting tor service"
  docker service scale "${BITSTACK_ELECTRUM_STACK_NAME}_tor=1" >/dev/null

  info "Waiting for the new onion address to publish (can take up to a minute)"
  local onion_host
  if onion_host="$(bitstack_wait_onion_hostname 60)"; then
    printf '%s\n' "${onion_host}" > "${BITSTACK_ONION_FILE}"
    ok "New onion address published -- run 'bitstack electrs show' to print it."
  else
    warn "Tor hidden service not ready yet -- check: docker service logs -f ${BITSTACK_ELECTRUM_STACK_NAME}_tor"
    warn "Once it is up, run 'bitstack electrs show' to print the new address."
  fi
}

cmd_electrs_rotate_onion() {
  local force=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_electrs; return 0 ;;
      -f|--force) force=1; shift ;;
      *) err "bitstack electrs rotate-onion: unexpected argument: $1 (see: bitstack electrs help)" ;;
    esac
  done

  bitstack_electrs_require_stack

  if (( ! force )); then
    warn "This permanently discards the current onion address -- anything configured to reach it (Sparrow, bookmarks, etc.) will need the new one."
    local reply
    read -r -p "Rotate the onion address now? [y/N] " reply </dev/tty
    case "${reply,,}" in y|yes) ;; *) info "Aborted; onion address unchanged."; return 0 ;; esac
  fi

  bitstack_electrs_rekey bitstack_electrs_wipe_hs
}

cmd_electrs_set() {
  case "${1:-}" in
    help|-h|--help) help_electrs; return 0 ;;
    key) shift ;;
    "") err "bitstack electrs set: missing subcommand (see: bitstack electrs help)" ;;
    *) err "bitstack electrs set: unknown subcommand: $1 (see: bitstack electrs help)" ;;
  esac

  help_requested "${1:-}" && { help_electrs; return 0; }
  (( $# == 1 )) || err "bitstack electrs set key: expected exactly one argument, the private key (see: bitstack electrs help)"

  bitstack_electrs_require_stack
  warn "This replaces the current onion address -- anything configured to reach the old one (Sparrow, bookmarks, etc.) will need the new one."
  bitstack_electrs_rekey bitstack_electrs_write_key "$1"
}

cmd_electrs_up() {
  help_requested "${1:-}" && { help_electrs; return 0; }
  (( $# == 0 )) || err "bitstack electrs up: unexpected argument: $1 (see: bitstack electrs help)"

  bitstack_require_node_user
  bitstack_ensure_bitcoind electrs
  bitstack_deploy_electrum
}

cmd_electrs_down() {
  help_requested "${1:-}" && { help_electrs; return 0; }
  (( $# == 0 )) || err "bitstack electrs down: unexpected argument: $1 (see: bitstack electrs help)"

  bitstack_require_node_user
  bitstack_remove_electrum
  ok "Stack '${BITSTACK_ELECTRUM_STACK_NAME}' stopped. The index and onion address were left in place."
}

cmd_electrs_restart() {
  help_requested "${1:-}" && { help_electrs; return 0; }
  (( $# == 0 )) || err "bitstack electrs restart: unexpected argument: $1 (see: bitstack electrs help)"

  bitstack_require_network_match
  cmd_electrs_down
  cmd_electrs_up
}

cmd_electrs_logs() {
  local follow=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_electrs; return 0 ;;
      -f|--follow) follow=1; shift ;;
      *) err "bitstack electrs logs: unexpected argument: $1 (see: bitstack electrs help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_service_logs "${BITSTACK_ELECTRUM_STACK_NAME}" electrs "${follow}" "bitstack electrs up"
}

# Shows the Tor onion address publishing electrs' Electrum RPC port,
# querying the running tor service and caching the result to
# BITSTACK_ONION_FILE for 'bitstack sparrow' to use later (including from a
# host that does not run the stack itself -- copy that file there). The
# address is sensitive: 'bitstack up' deliberately does not print it.
cmd_electrs_show() {
  help_requested "${1:-}" && { help_electrs; return 0; }
  (( $# == 0 )) || err "bitstack electrs show: unexpected argument: $1 (see: bitstack electrs help)"

  bitstack_require_node_user
  bitstack_require_network_match

  local host
  if host="$(bitstack_wait_onion_hostname 5)"; then
    printf '%s\n' "${host}" > "${BITSTACK_ONION_FILE}"
  elif [[ -f "${BITSTACK_ONION_FILE}" ]]; then
    host="$(<"${BITSTACK_ONION_FILE}")"
    warn "Tor hidden service not reachable right now; showing the last-known address."
  else
    err "No onion endpoint known -- run 'bitstack up' first."
  fi

  ok "Onion endpoint: tcp://${host}:50001"
}

cmd_electrs() {
  case "${1:-}" in
    ""|help|-h|--help) help_electrs; return 0 ;;
    up)     shift; cmd_electrs_up "$@" ;;
    down)   shift; cmd_electrs_down "$@" ;;
    restart) shift; cmd_electrs_restart "$@" ;;
    show) shift; cmd_electrs_show "$@" ;;
    rotate-onion) shift; cmd_electrs_rotate_onion "$@" ;;
    set)  shift; cmd_electrs_set "$@" ;;
    logs) shift; cmd_electrs_logs "$@" ;;
    *) err "bitstack electrs: unknown subcommand: $1 (see: bitstack electrs help)" ;;
  esac
}

# Sparrow's config file for the current network. Test networks use a Sparrow
# home of their own ('--dir' in cmd_sparrow), with a subdirectory per network.
bitstack_sparrow_config() {
  if [[ "${BITSTACK_NETWORK}" == "mainnet" ]]; then
    printf '%s/.sparrow/config' "${BITSTACK_NODE_HOME}"
  else
    printf '%s/sparrow/%s/config' "${BITSTACK_DATA_DIR}/${BITSTACK_NETWORK}" "${BITSTACK_NETWORK}"
  fi
}

# Idempotently patches Sparrow's config so Sparrow points at the given
# Electrum server on next launch, preserving every other Sparrow preference
# (wallet list, theme, etc.) already in that file.
bitstack_write_sparrow_server() {
  local url="$1" cfg tmp
  cfg="$(bitstack_sparrow_config)"
  mkdir -p "$(dirname "${cfg}")"
  tmp="$(mktemp)"
  if [[ -f "${cfg}" ]]; then
    jq --arg url "${url}" \
      '.mode="ONLINE" | .serverType="ELECTRUM_SERVER" | .electrumServer=$url | .useProxy=false' \
      "${cfg}" > "${tmp}"
  else
    jq -n --arg url "${url}" \
      '{mode:"ONLINE", serverType:"ELECTRUM_SERVER", electrumServer:$url, useProxy:false}' \
      > "${tmp}"
  fi
  mv "${tmp}" "${cfg}"
}

# Best-effort desktop dark/light mode detection so 'bitstack sparrow' can
# match Sparrow's theme to the OS setting on every launch -- Sparrow itself
# has no such detection (its Theme is a fixed LIGHT/DARK choice with no
# system-following code anywhere in its source). Prints LIGHT or DARK and
# returns 0, or returns 1 with no output if no signal is available; callers
# should leave the 'theme' config key untouched in that case rather than
# guess. GNOME 42+'s color-scheme key is authoritative when present; older
# GNOME/Ubuntu (including this host) only exposes it via the gtk-theme name
# (e.g. "Yaru-dark").
bitstack_detect_os_theme() {
  command -v gsettings >/dev/null 2>&1 || return 1

  local scheme
  scheme="$(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null)" || scheme=""
  case "$scheme" in
    *prefer-dark*) printf 'DARK\n'; return 0 ;;
    *prefer-light*|*'default'*) printf 'LIGHT\n'; return 0 ;;
  esac

  local gtk_theme
  gtk_theme="$(gsettings get org.gnome.desktop.interface gtk-theme 2>/dev/null)" || gtk_theme=""
  [[ -n "$gtk_theme" ]] || return 1
  if [[ "${gtk_theme,,}" == *dark* ]]; then
    printf 'DARK\n'
  else
    printf 'LIGHT\n'
  fi
}

# Idempotently patches ~/.sparrow/config's 'theme' key, preserving every
# other Sparrow preference already in that file. No-op (leaves any existing
# theme alone) if the config doesn't exist yet -- bitstack_ensure_sparrow_
# installed always creates one before this runs, so that's only reachable
# if jq itself is missing, which cmd_sparrow already guards against.
bitstack_write_sparrow_theme() {
  local theme="$1" cfg tmp
  cfg="$(bitstack_sparrow_config)"
  [[ -f "${cfg}" ]] || return 0
  tmp="$(mktemp)"
  jq --arg theme "${theme}" '.theme=$theme' "${cfg}" > "${tmp}"
  mv "${tmp}" "${cfg}"
}

# Installs Sparrow (host GUI wallet) into BITSTACK_SPARROW_DIR, verifying the
# release tarball via craigraw's GPG signature over the release manifest and
# the manifest's SHA256 hash, then wires up a desktop launcher and a
# ~/.sparrow/config (won't overwrite one that already exists). Idempotent:
# skips when the latest release is already installed (bitstack_app_current).
bitstack_ensure_sparrow_installed() {
  bitstack_app_current "${BITSTACK_SPARROW_DIR}/bin/Sparrow" sparrowwallet/sparrow && return 0

  bitstack_require_siblings "${SCRIPT_DIR}" BITSTACK_SPARROW_SIBLINGS
  command -v jq >/dev/null 2>&1 || err "jq is required to configure Sparrow -- run ./setup.sh first."

  local node_uid node_gid
  node_uid="$(id -u "${BITSTACK_NODE_USER}")"
  node_gid="$(id -g "${BITSTACK_NODE_USER}")"

  local sparrow_version
  sparrow_version="$(bitstack_latest_tag sparrowwallet/sparrow "${BITSTACK_SPARROW_FALLBACK}")"
  info "Installing Sparrow ${sparrow_version}"

  local tmp
  tmp="$(mktemp -d)"
  # expand tmp now: it's local, and set -e exiting mid-function drops
  # locals before a deferred (single-quoted) RETURN trap would see them
  # shellcheck disable=SC2064
  trap "rm -rf '${tmp}'" RETURN
  cd "${tmp}"

  local tarball="sparrowwallet-${sparrow_version}-x86_64.tar.gz"
  local manifest="sparrow-${sparrow_version}-manifest.txt"
  local base="https://github.com/sparrowwallet/sparrow/releases/download/${sparrow_version}"
  curl -fsSLO "${base}/${tarball}"
  curl -fsSLO "${base}/${manifest}"
  curl -fsSLO "${base}/${manifest}.asc"

  # verify craig raw's signature over the manifest, then the tarball hash
  curl -fsSL https://keybase.io/craigraw/pgp_keys.asc | gpg --import
  gpg --verify "${manifest}.asc" "${manifest}"
  sha256sum --ignore-missing -c "${manifest}"

  tar -xzf "${tarball}"        # extracts a capitalized 'Sparrow' dir
  printf '%s\n' "${sparrow_version}" > Sparrow/.bitstack-version
  sudo rm -rf "${BITSTACK_SPARROW_DIR}"
  sudo mv Sparrow "${BITSTACK_SPARROW_DIR}"
  sudo chown -R "${node_uid}:${node_gid}" "${BITSTACK_SPARROW_DIR}"

  # desktop launcher
  mkdir -p "${BITSTACK_NODE_HOME}/.local/share/applications"
  cat > "${BITSTACK_NODE_HOME}/.local/share/applications/sparrow.desktop" <<DESKTOP
[Desktop Entry]
Name=Sparrow
Comment=Bitcoin Wallet
Exec=${BITSTACK_SPARROW_DIR}/bin/Sparrow
Icon=${BITSTACK_SPARROW_DIR}/lib/Sparrow.png
Terminal=false
Type=Application
Categories=Utility;Finance;
DESKTOP
  chown "${node_uid}:${node_gid}" "${BITSTACK_NODE_HOME}/.local/share/applications/sparrow.desktop"

  # best-effort: point Sparrow at local electrs (won't overwrite an existing config)
  mkdir -p "${BITSTACK_NODE_HOME}/.sparrow"
  if [[ ! -f "${BITSTACK_NODE_HOME}/.sparrow/config" ]]; then
    install -o "${node_uid}" -g "${node_gid}" -m 0644 \
      "${SCRIPT_DIR}/app_config/sparrow-config.json" "${BITSTACK_NODE_HOME}/.sparrow/config"
  fi
  chown -R "${node_uid}:${node_gid}" "${BITSTACK_NODE_HOME}/.sparrow"

  ok "Sparrow ${sparrow_version} installed."
}

# Picks the Electrum server for Sparrow and launches it, installing Sparrow
# first if this is the first run. With no argument, defaults to 'local' when
# electrs is reachable on 127.0.0.1:50001 (co-resident with this host) and
# falls back to the Tor onion endpoint otherwise -- e.g. running this on a
# separate client machine.
cmd_sparrow() {
  local target=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_sparrow; return 0 ;;
      local|onion)
        [[ -z "$target" ]] || err "bitstack sparrow: unexpected argument: $1 (see: bitstack sparrow help)"
        target="$1"; shift ;;
      *) err "bitstack sparrow: unexpected argument: $1 (see: bitstack sparrow help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_require_network_match
  bitstack_ensure_sparrow_installed

  # Always verified against the live service, even for an explicit
  # target -- writing an unreachable address to Sparrow's config would
  # otherwise fail silently (Sparrow just sits there unable to connect,
  # with no indication from this command that it never had a chance).
  local electrum_url
  if [[ -z "$target" || "$target" == "local" ]]; then
    if bitstack_electrs_local_reachable; then
      target="local"
      electrum_url="tcp://127.0.0.1:50001"
    elif [[ "$target" == "local" ]]; then
      err "Local electrs (tcp://127.0.0.1:50001) is not reachable -- is the stack running on this host? ('bitstack up')"
    fi
  fi

  if [[ -z "${electrum_url:-}" ]]; then
    local onion_host
    onion_host="$(bitstack_resolve_onion_host)" \
      || err "Neither local electrs (tcp://127.0.0.1:50001) nor a known onion endpoint is reachable -- run 'bitstack up' or 'bitstack electrs show' on the electrs host, or copy its ${BITSTACK_ONION_FILE} here."
    target="onion"
    electrum_url="tcp://${onion_host}:50001"
  fi

  bitstack_write_sparrow_server "${electrum_url}"

  local os_theme
  if os_theme="$(bitstack_detect_os_theme)"; then
    bitstack_write_sparrow_theme "${os_theme}"
  fi

  # Never print the onion address (sensitive).
  if [[ "$target" == "onion" ]]; then
    info "Launching Sparrow (onion; run 'bitstack electrs show' to print the address)"
  else
    info "Launching Sparrow (${target}: ${electrum_url})"
  fi
  local -a opts=()
  [[ "${BITSTACK_NETWORK}" == "mainnet" ]] \
    || opts=(--dir "${BITSTACK_DATA_DIR}/${BITSTACK_NETWORK}/sparrow" --network "${BITSTACK_NETWORK}")
  exec "${BITSTACK_SPARROW_DIR}/bin/Sparrow" "${opts[@]}"
}

# Idempotently ensures the deployed bitcoin.conf carries the one setting
# Bisq's SPV wallet needs beyond what electrs already requires (server=1,
# listen=1, prune=0 are already in app_config/bitcoin.conf, and satisfy
# both apps). peerbloomfilters=1 is Bitcoin Core's own default already, but
# pinned here explicitly -- both so a node deployed before this setting
# existed still gets it, and so a future Core default change can't silently
# break Bisq. No-op if bitcoin.conf hasn't been deployed yet: nothing to
# patch, 'bitstack up' lays down the (already-updated) template itself on
# its first run.
bitstack_ensure_bitcoin_conf_bisq() {
  local conf="${BITSTACK_BITCOIN_DIR}/bitcoin.conf"
  if [[ ! -f "${conf}" ]]; then
    info "No deployed bitcoin.conf yet -- run 'bitstack up' first for a local node Bisq/electrs can both use."
    return 0
  fi
  grep -qE '^peerbloomfilters=1[[:space:]]*$' "${conf}" && return 0

  info "Enabling peerbloomfilters in ${conf} (required by Bisq's SPV wallet)"
  # At the top: the end of the file may belong to a [section] for a test network.
  sed -i '1i # required by Bisq (SPV wallet bloom filtering)\npeerbloomfilters=1\n' "${conf}"

  if bitstack_stack_exists "${BITSTACK_STACK_NAME}"; then
    warn "bitcoind is running with the old config -- run 'bitstack restart' to apply peerbloomfilters=1."
  fi
}

# Installs Bisq (host GUI app) into BITSTACK_BISQ_DIR, verifying the .deb
# release asset against its detached GPG signature (Bisq ships one .asc per
# binary, not a signed manifest like Sparrow's) using the signing key fetched
# from bisq.network -- independent of GitHub, same reasoning as Sparrow's
# keybase.io fetch. Idempotent: skips when the latest release is already
# installed (bitstack_app_current). The .deb's own bundled desktop file already has correct absolute
# Exec/Icon paths for BITSTACK_BISQ_DIR (it was built assuming /opt/bisq),
# so it's copied as-is rather than authored by hand like Sparrow's.
bitstack_ensure_bisq_installed() {
  bitstack_app_current "${BITSTACK_BISQ_DIR}/bin/Bisq" bisq-network/bisq && return 0

  local node_uid node_gid
  node_uid="$(id -u "${BITSTACK_NODE_USER}")"
  node_gid="$(id -g "${BITSTACK_NODE_USER}")"

  local bisq_tag bisq_version
  bisq_tag="$(bitstack_latest_tag bisq-network/bisq "${BITSTACK_BISQ_FALLBACK}")"
  bisq_version="${bisq_tag#v}"
  info "Installing Bisq ${bisq_version}"

  local tmp
  tmp="$(mktemp -d)"
  # shellcheck disable=SC2064
  trap "rm -rf '${tmp}'" RETURN
  cd "${tmp}"

  local deb="Bisq-64bit-${bisq_version}.deb"
  local base="https://github.com/bisq-network/bisq/releases/download/${bisq_tag}"
  curl -fsSLO "${base}/${deb}"
  curl -fsSLO "${base}/${deb}.asc"

  curl -fsSL "${BITSTACK_BISQ_SIGNING_KEY_URL}" | gpg --import
  gpg --verify "${deb}.asc" "${deb}"

  mkdir extracted
  dpkg -x "${deb}" extracted
  printf '%s\n' "${bisq_tag}" > extracted/opt/bisq/.bitstack-version
  sudo rm -rf "${BITSTACK_BISQ_DIR}"
  sudo mv extracted/opt/bisq "${BITSTACK_BISQ_DIR}"
  sudo chown -R "${node_uid}:${node_gid}" "${BITSTACK_BISQ_DIR}"

  mkdir -p "${BITSTACK_NODE_HOME}/.local/share/applications"
  install -o "${node_uid}" -g "${node_gid}" -m 0644 \
    "${BITSTACK_BISQ_DIR}/lib/bisq-Bisq.desktop" \
    "${BITSTACK_NODE_HOME}/.local/share/applications/bisq.desktop"

  ok "Bisq ${bisq_version} installed."
}

# Installs Bisq on first run, ensures the shared bitcoin.conf is compatible
# with it (see bitstack_ensure_bitcoin_conf_bisq), then launches it. Unlike
# 'bitstack sparrow', this does NOT require the stack to be up -- Bisq talks
# to bitcoind directly over the P2P port (8333, already published to the
# host by stacks/bitcoind.yml) for its own SPV wallet, and runs its own trading
# network over its own bundled Tor client, so it has no dependency on
# electrs at all. 'bitstack sparrow' still requires electrs running first;
# that requirement is unchanged and unrelated to this command.
cmd_bisq() {
  help_requested "${1:-}" && { help_bisq; return 0; }
  (( $# == 0 )) || err "bitstack bisq: unexpected argument: $1 (see: bitstack bisq help)"

  bitstack_require_node_user
  bitstack_require_mainnet bisq
  bitstack_require_network_match
  bitstack_ensure_bitcoin_conf_bisq
  bitstack_ensure_bisq_installed

  info "Launching Bisq"
  exec "${BITSTACK_BISQ_DIR}/bin/Bisq"
}

# phoenixd's own first-run prompts need a terminal, which a swarm service does
# not have, so stacks/phoenixd.yml passes --agree-to-terms-of-service and this
# asks instead. phoenixd writes seed.dat on its first start, so an existing
# one means the wallet was already set up. $1 is the pass entry the wallet will
# be seeded from, or empty if phoenixd generates the seed.
bitstack_confirm_phoenixd_wallet() {
  [[ ! -e "${BITSTACK_PHOENIXD_DIR}/seed.dat" ]] || return 0

  local source="phoenixd will create one"
  [[ -z "$1" ]] || source="one will be set up from pass entry $1"
  cat <<INFO

No wallet found in ${BITSTACK_PHOENIXD_DIR}; ${source}.

  - phoenixd is self-custodial: you alone are responsible for your funds.
  - Back up ${BITSTACK_PHOENIXD_DIR}/seed.dat once it is created, or you risk
    losing your funds.
  - Never use the same seed in another Phoenix instance, mobile or server; it
    causes channel force-closes.
  - Liquidity is managed automatically. The fee to create your first channel
    can be significant, and payments too small to cover it become fee credit,
    which is non-refundable. See https://phoenix.acinq.co/server/auto-liquidity

INFO
  # Probe the terminal separately: read prints its prompt on stderr, so
  # silencing read itself would hide the prompt.
  { : </dev/tty; } 2>/dev/null \
    || err "Creating a phoenixd wallet needs confirmation -- run 'bitstack phoenixd up' in a terminal."
  local reply=""
  read -r -p "Type 'I understand' to continue: " reply </dev/tty || true
  [[ "${reply,,}" == "i understand" ]] || err "Not confirmed; no wallet was created."
}

# Pass entry used when --words is given without a name.
bitstack_default_seed_entry() { printf 'bitstack/%s/seed0' "${BITSTACK_NETWORK}"; }

# Copy the seed phoenixd generated from seed.dat to pass entry $1. Test networks
# only: a mainnet seed in pass must always come from the user.
bitstack_export_phoenixd_seed() {
  local entry="$1" seed="${BITSTACK_PHOENIXD_DIR}/seed.dat" words="" waited=0
  [[ "${BITSTACK_NETWORK}" == "testnet" ]] \
    || err "A generated seed is never stored in pass for ${BITSTACK_NETWORK} -- add your own: pass insert ${entry}"
  # phoenixd writes seed.dat as it starts, before it connects to electrs. The
  # check also skips a file that is still being written.
  until [[ -f "${seed}" ]] \
      && words="$(python3 "${SCRIPT_DIR}/scripts/bip39-check.py" 2>/dev/null <"${seed}")"; do
    ((waited < 60)) \
      || err "No valid seed in ${seed}, so nothing was stored in pass -- check 'bitstack phoenixd logs', then run this command again."
    sleep 1
    ((waited += 1))
  done
  printf '%s\n' "${words}" | pass insert -m "${entry}" >/dev/null \
    || err "Could not store the seed in pass at ${entry} -- run this command again to retry. It is still in ${seed}."
  ok "Stored the ${BITSTACK_NETWORK} seed from ${seed} in pass at ${entry}"
}

# Make sure pass entry $1 exists, offering to add it if not. Returns 1 if it is
# missing but should be filled with the seed phoenixd generates: only for the
# default entry on testnet. Tests for the file because 'pass show' fails the
# same way for a missing entry and a locked key.
bitstack_ensure_pass_entry() {
  local entry="$1"
  command -v pass >/dev/null 2>&1 \
    || err "--words needs pass -- install it with: sudo apt-get install pass"
  local store="${PASSWORD_STORE_DIR:-${HOME}/.password-store}"
  [[ ! -f "${store}/${entry}.gpg" ]] || return 0
  [[ -f "${store}/.gpg-id" ]] \
    || err "The pass password store is not set up -- run: pass init <gpg-id>"

  if [[ "${BITSTACK_NETWORK}" == "testnet" && "${entry}" == "$(bitstack_default_seed_entry)" ]]; then
    return 1
  fi

  warn "No seed words found in pass at ${entry}."
  { : </dev/tty; } 2>/dev/null || err "Add them first: pass insert ${entry}"
  local reply=""
  read -r -p "Add them now? [y/N]: " reply </dev/tty || true
  [[ "${reply,,}" =~ ^y(es)?$ ]] || err "Nothing added. To add them yourself: pass insert ${entry}"
  info "Enter all the words on one line, separated by spaces. They are not shown, and are asked for twice."
  pass insert "${entry}" </dev/tty || err "Could not add the words -- try: pass insert ${entry}"
  [[ -f "${store}/${entry}.gpg" ]] || err "Nothing was added at ${entry} -- try: pass insert ${entry}"
}

# Print the validated seed words from the first line of pass entry $1. For
# capture only: never let this reach the terminal.
bitstack_read_seed_words() {
  local entry="$1" content words
  content="$(pass show "${entry}")" || err "Could not read ${entry} from pass -- check: pass show ${entry}"
  # printf is a builtin, so the words never appear in a process list
  words="$(printf '%s\n' "${content%%$'\n'*}" | python3 "${SCRIPT_DIR}/scripts/bip39-check.py")" \
    || err "The first line of pass entry ${entry} is not a valid BIP39 seed (see above) -- fix it with: pass edit ${entry}"
  printf '%s' "${words}"
}

# Create the phoenixd wallet from seed words $1. phoenixd uses an existing
# seed.dat instead of generating one. ln fails rather than replace a seed.dat
# that appeared in the meantime.
bitstack_write_phoenixd_seed() {
  local seed="${BITSTACK_PHOENIXD_DIR}/seed.dat" tmp
  tmp="$(mktemp "${BITSTACK_PHOENIXD_DIR}/.seed.XXXXXX")"   # mode 600
  if ! printf '%s' "$1" >"${tmp}" || ! ln -T "${tmp}" "${seed}"; then
    rm -f "${tmp}"
    err "Could not create ${seed}"
  fi
  rm -f "${tmp}"
}

# Builds the local/phoenixd image if needed and deploys stacks/phoenixd.yml as
# its own swarm stack on the bitcoind stack's overlay network, like
# bitstack_deploy_clightning. Never a side effect of 'bitstack up', but starts
# bitcoind and electrs itself if they are not running. $1, if not empty, is the
# pass entry holding the seed words for the wallet.
bitstack_deploy_phoenixd() {
  local seed_entry="$1" seed_words="" export_entry="" seed_file="${BITSTACK_PHOENIXD_DIR}/seed.dat"
  bitstack_require_siblings "${SCRIPT_DIR}" BITSTACK_PHOENIXD_SIBLINGS
  bitstack_require_network_match

  [[ "${BITSTACK_NETWORK}" =~ ^(mainnet|testnet)$ ]] \
    || err "phoenixd does not support ${BITSTACK_NETWORK}, only mainnet and testnet."

  # Earlier versions ran phoenixd in the foreground as a container of this
  # name. Two instances must never share a wallet.
  [[ "$(docker container inspect -f '{{.State.Running}}' phoenixd 2>/dev/null)" != "true" ]] \
    || err "phoenixd is already running outside the stack -- stop it first: docker stop phoenixd"

  if [[ -n "${seed_entry}" ]]; then
    if [[ ! -e "${seed_file}" ]] && bitstack_stack_exists "${BITSTACK_PHOENIXD_STACK_NAME}"; then
      err "phoenixd is running but ${seed_file} is missing -- run 'bitstack phoenixd down' first."
    fi
    bitstack_ensure_pass_entry "${seed_entry}" || { export_entry="${seed_entry}"; seed_entry=""; }
  fi
  if [[ -n "${seed_entry}" ]]; then
    seed_words="$(bitstack_read_seed_words "${seed_entry}")" || exit 1
    if [[ -e "${seed_file}" ]]; then
      # An existing seed is never replaced: it may be the only copy.
      [[ "$(tr -s '[:space:]' ' ' <"${seed_file}" | sed 's/^ //; s/ $//')" == "${seed_words}" ]] \
        || err "${BITSTACK_PHOENIXD_DIR} already holds a wallet with a different seed. To keep it and start another, run 'bitstack phoenixd down', move ${BITSTACK_PHOENIXD_DIR} somewhere safe, then try again."
      info "The wallet in ${BITSTACK_PHOENIXD_DIR} already uses the seed from ${seed_entry}"
      seed_words=""
    fi
  fi

  bitstack_confirm_phoenixd_wallet "${seed_entry}"

  # phoenixd retries electrs until it answers but opens its API only then, so
  # allow time for a cold start.
  local api_timeout=60
  [[ -n "$(bitstack_bitcoind_container)" && -n "$(bitstack_electrs_container)" ]] || api_timeout=300
  bitstack_ensure_bitcoind phoenixd
  bitstack_ensure_electrs phoenixd

  local phoenixd_tag phoenixd_version image_version
  phoenixd_tag="$(bitstack_latest_tag ACINQ/phoenixd "${BITSTACK_PHOENIXD_FALLBACK}")"
  phoenixd_version="${phoenixd_tag#v}"
  image_version="${phoenixd_version}-${BITSTACK_PHOENIXD_IMAGE_REVISION}"

  bitstack_ensure_image "local/phoenixd:${image_version}" \
    docker build \
      --build-arg PHOENIXD_VERSION="${phoenixd_tag}" \
      -t "local/phoenixd:${image_version}" \
      -f "${SCRIPT_DIR}/app_config/phoenixd.Dockerfile" "${SCRIPT_DIR}/app_config"

  # Swarm rejects a bind mount whose source does not exist.
  mkdir -p "${BITSTACK_PHOENIXD_DIR}"

  if [[ -n "${seed_words}" ]]; then
    bitstack_write_phoenixd_seed "${seed_words}"
    ok "Wallet seeded from pass entry ${seed_entry}"
  fi

  info "Deploying stack '${BITSTACK_PHOENIXD_STACK_NAME}' (phoenixd ${phoenixd_version})"
  PHOENIXD_VERSION="${image_version}" \
    PHOENIXD_DIR="${BITSTACK_PHOENIXD_DIR}" \
    PHOENIXD_CHAIN="${BITSTACK_NETWORK}" \
    BTC_NETWORK_NAME="${BITSTACK_NETWORK_NAME}" \
    docker stack deploy --resolve-image never \
    -c "${SCRIPT_DIR}/stacks/phoenixd.yml" "${BITSTACK_PHOENIXD_STACK_NAME}"

  ok "Stack '${BITSTACK_PHOENIXD_STACK_NAME}' deployed."

  [[ -z "${export_entry}" ]] || bitstack_export_phoenixd_seed "${export_entry}"

  info "Waiting for phoenixd to connect to electrs (up to ${api_timeout}s)"
  if bitstack_wait_phoenixd_api "${api_timeout}"; then
    cat <<INFO

Stack:  docker stack services ${BITSTACK_PHOENIXD_STACK_NAME}
Logs:   bitstack phoenixd logs -f
CLI:    bitstack phoenix-cli <command> [args...]
Backup: ${BITSTACK_PHOENIXD_DIR}/seed.dat

INFO
  else
    warn "phoenixd is not ready yet. It keeps retrying until electrs answers, which can take a while if bitcoind or electrs is still syncing."
    warn "Check: bitstack info, and bitstack phoenixd logs -f"
  fi
}

cmd_phoenixd_up() {
  local seed_name seed_entry=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_phoenixd; return 0 ;;
      --words|--words=)
        seed_entry="$(bitstack_default_seed_entry)"
        shift ;;
      --words=*)
        seed_name="${1#*=}"
        # Also keeps the name from leaving bitstack/phoenixd/ in the store.
        [[ "${seed_name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
          || err "bitstack phoenixd up: --words takes the name of a pass entry, made of letters, digits, '.', '_' and '-' (not the words themselves)"
        seed_entry="bitstack/phoenixd/${seed_name}"
        shift ;;
      *) err "bitstack phoenixd up: unexpected argument: $1 (see: bitstack phoenixd help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_deploy_phoenixd "${seed_entry}"
}


# Idempotent: fine to call with no phoenixd stack up.
cmd_phoenixd_down() {
  help_requested "${1:-}" && { help_phoenixd; return 0; }
  (( $# == 0 )) || err "bitstack phoenixd down: unexpected argument: $1 (see: bitstack phoenixd help)"

  bitstack_require_node_user
  bitstack_remove_stack "${BITSTACK_PHOENIXD_STACK_NAME}"
  ok "Stack '${BITSTACK_PHOENIXD_STACK_NAME}' stopped. Wallet data under ${BITSTACK_PHOENIXD_DIR} was left in place."
}

cmd_phoenixd_restart() {
  help_requested "${1:-}" && { help_phoenixd; return 0; }
  (( $# == 0 )) || err "bitstack phoenixd restart: unexpected argument: $1 (see: bitstack phoenixd help)"

  bitstack_require_network_match
  cmd_phoenixd_down
  cmd_phoenixd_up
}

cmd_phoenixd_logs() {
  local follow=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_phoenixd; return 0 ;;
      -f|--follow) follow=1; shift ;;
      *) err "bitstack phoenixd logs: unexpected argument: $1 (see: bitstack phoenixd help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_service_logs "${BITSTACK_PHOENIXD_STACK_NAME}" phoenixd "${follow}" "bitstack phoenixd up"
}

cmd_phoenixd() {
  case "${1:-}" in
    ""|help|-h|--help) help_phoenixd; return 0 ;;
    up)      shift; cmd_phoenixd_up "$@" ;;
    down)    shift; cmd_phoenixd_down "$@" ;;
    restart) shift; cmd_phoenixd_restart "$@" ;;
    logs)    shift; cmd_phoenixd_logs "$@" ;;
    *) err "bitstack phoenixd: unknown subcommand: $1 (see: bitstack phoenixd help)" ;;
  esac
}

# Passthrough wrapper: forwards every argument verbatim to phoenix-cli inside
# the running phoenixd container, where it reads the API password from
# phoenix.conf in the shared data dir. phoenix-cli has no 'help' subcommand
# (only --help), so unlike cmd_bitcoin_cli a bare 'help' shows this wrapper's
# own page and --help still reaches phoenix-cli.
cmd_phoenix_cli() {
  [[ "${1:-}" == "help" ]] && { help_phoenix_cli; return 0; }

  bitstack_require_node_user
  bitstack_stack_exists "${BITSTACK_PHOENIXD_STACK_NAME}" || err "Stack '${BITSTACK_PHOENIXD_STACK_NAME}' is not running -- run 'bitstack phoenixd up' first."
  bitstack_require_network_match

  local container
  container="$(bitstack_phoenixd_container)"
  [[ -n "$container" ]] \
    || err "phoenixd container not found (stack up but service not ready?) -- check: docker service ps ${BITSTACK_PHOENIXD_STACK_NAME}_phoenixd"

  docker exec -i "$container" phoenix-cli "$@"
}

# Builds the local/clightning image (skipped once its resolved-version tag
# already exists locally, like 'bitstack up's images), prepares
# BITSTACK_CLIGHTNING_DIR, and deploys stacks/clightning.yml as its own separate
# swarm stack (BITSTACK_CLN_STACK_NAME) joining the bitcoind stack's overlay
# network. This is the only place lightningd starts -- never a side effect
# of 'bitstack up' -- and starts bitcoind first if it is not running, since
# lightningd talks to bitcoind over that network.
bitstack_deploy_clightning() {
  bitstack_require_siblings "${SCRIPT_DIR}" BITSTACK_CLN_SIBLINGS
  bitstack_require_network_match

  # lightningd needs an answer from bitcoind, so allow time for a cold start.
  local rpc_timeout=60
  [[ -n "$(bitstack_bitcoind_container)" ]] || rpc_timeout=300
  bitstack_ensure_bitcoind clightning

  local node_uid node_gid
  node_uid="$(id -u "${BITSTACK_NODE_USER}")"
  node_gid="$(id -g "${BITSTACK_NODE_USER}")"

  local clightning_tag clightning_version bitcoind_image
  bitcoind_image="$(bitstack_bitcoind_image)"
  clightning_tag="$(bitstack_latest_tag ElementsProject/lightning "${BITSTACK_CLIGHTNING_FALLBACK}")"
  clightning_version="${clightning_tag#v}"

  bitstack_ensure_image "local/clightning:${clightning_version}" \
    docker build \
      --build-arg CLIGHTNING_VERSION="${clightning_tag}" \
      --build-arg BITCOIND_IMAGE="${bitcoind_image}" \
      --build-arg UID="${node_uid}" --build-arg GID="${node_gid}" \
      -t "local/clightning:${clightning_version}" \
      -f "${SCRIPT_DIR}/app_config/clightning.Dockerfile" "${SCRIPT_DIR}/app_config"

  info "Preparing ${BITSTACK_CLIGHTNING_DIR}"
  mkdir -p "${BITSTACK_CLIGHTNING_DIR}"
  chown "${node_uid}:${node_gid}" "${BITSTACK_CLIGHTNING_DIR}"

  info "Deploying stack '${BITSTACK_CLN_STACK_NAME}' (lightningd ${clightning_version})"
  CLIGHTNING_VERSION="${clightning_version}" \
    CLIGHTNING_DIR="${BITSTACK_CLIGHTNING_DIR}" \
    DAEMON_NETWORK="${BITSTACK_DAEMON_NETWORK}" \
    CLN_PORT="${BITSTACK_CLN_PORT}" \
    BITCOIN_DIR="${BITSTACK_BITCOIN_DIR}" \
    BTC_NETWORK_NAME="${BITSTACK_NETWORK_NAME}" \
    docker stack deploy --resolve-image never \
    -c "${SCRIPT_DIR}/stacks/clightning.yml" "${BITSTACK_CLN_STACK_NAME}"

  ok "Stack '${BITSTACK_CLN_STACK_NAME}' deployed."

  info "Waiting for lightningd's RPC to come up (first run generates its HSM seed; can take a bit)"
  local container node_id=""
  if container="$(bitstack_wait_clightning_rpc "${rpc_timeout}")"; then
    if command -v jq >/dev/null 2>&1; then
      node_id="$(docker exec "$container" lightning-cli --network="${BITSTACK_DAEMON_NETWORK}" --lightning-dir="${BITSTACK_CLIGHTNING_DIR}" getinfo 2>/dev/null | jq -r '.id' 2>/dev/null)"
    fi
    cat <<INFO

Stack:  docker stack services ${BITSTACK_CLN_STACK_NAME}
Logs:   bitstack clightning logs -f
CLI:    bitstack clightning-cli <command> [args...]
Node:   ${node_id:-unknown}@<this host>:${BITSTACK_CLN_PORT}

INFO
  else
    warn "lightningd RPC not ready yet -- check: docker service logs -f ${BITSTACK_CLN_STACK_NAME}_lightningd"
  fi
}
cmd_clightning_up() {
  help_requested "${1:-}" && { help_clightning; return 0; }
  (( $# == 0 )) || err "bitstack clightning up: unexpected argument: $1 (see: bitstack clightning help)"

  bitstack_require_node_user
  bitstack_deploy_clightning
}


cmd_clightning_down() {
  help_requested "${1:-}" && { help_clightning; return 0; }
  (( $# == 0 )) || err "bitstack clightning down: unexpected argument: $1 (see: bitstack clightning help)"

  bitstack_require_node_user
  bitstack_remove_stack "${BITSTACK_CLN_STACK_NAME}"
  ok "Stack '${BITSTACK_CLN_STACK_NAME}' stopped. Node data under ${BITSTACK_CLIGHTNING_DIR} was left in place."
}

cmd_clightning_restart() {
  help_requested "${1:-}" && { help_clightning; return 0; }
  (( $# == 0 )) || err "bitstack clightning restart: unexpected argument: $1 (see: bitstack clightning help)"

  bitstack_require_network_match
  cmd_clightning_down
  cmd_clightning_up
}

cmd_clightning_logs() {
  local follow=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      help|-h|--help) help_clightning; return 0 ;;
      -f|--follow) follow=1; shift ;;
      *) err "bitstack clightning logs: unexpected argument: $1 (see: bitstack clightning help)" ;;
    esac
  done

  bitstack_require_node_user
  bitstack_service_logs "${BITSTACK_CLN_STACK_NAME}" lightningd "${follow}" "bitstack clightning up"
}

cmd_clightning() {
  case "${1:-}" in
    ""|help|-h|--help) help_clightning; return 0 ;;
    up)      shift; cmd_clightning_up "$@" ;;
    down)    shift; cmd_clightning_down "$@" ;;
    restart) shift; cmd_clightning_restart "$@" ;;
    logs)    shift; cmd_clightning_logs "$@" ;;
    *) err "bitstack clightning: unknown subcommand: $1 (see: bitstack clightning help)" ;;
  esac
}

# Passthrough wrapper: forwards every argument verbatim to lightning-cli
# inside the running lightningd container, same reasoning as
# cmd_bitcoin_cli (no 'help' interception -- lightning-cli has its own help
# command). Unlike cmd_bitcoin_cli, output isn't captured/reformatted --
# lightning-cli already prints pretty-printed JSON by default -- so this
# streams straight through and relies on 'set -e' to propagate a nonzero
# lightning-cli exit code as bitstack's own exit code.
cmd_clightning_cli() {
  bitstack_require_node_user
  bitstack_stack_exists "${BITSTACK_CLN_STACK_NAME}" || err "Stack '${BITSTACK_CLN_STACK_NAME}' is not running -- run 'bitstack clightning up' first."
  bitstack_require_network_match

  local container
  container="$(bitstack_clightning_container)"
  [[ -n "$container" ]] \
    || err "lightningd container not found (stack up but service not ready?) -- check: docker service ps ${BITSTACK_CLN_STACK_NAME}_lightningd"

  docker exec -i "$container" lightning-cli --network="${BITSTACK_DAEMON_NETWORK}" --lightning-dir="${BITSTACK_CLIGHTNING_DIR}" "$@"
}

# Build a multisig wallet descriptor from hardware wallet key exports.
# scripts/multisig-descriptor.py reads the vendor files and assembles the
# descriptor; bitcoind validates it, computes its checksum, and derives the
# first address. The keys go no further than the local node.
cmd_multisig() {
  if (( $# == 0 )) || help_requested "$1"; then help_multisig; return 0; fi

  local output="" force=0 opts=() args=()
  while (( $# > 0 )); do
    case "$1" in
      -o|--output) [[ -n "${2:-}" ]] || err "bitstack multisig: $1 needs a file name"; output="$2"; shift ;;
      -f|--force) force=1 ;;
      --taproot) opts+=(--taproot) ;;
      --) shift; args+=("$@"); break ;;
      -*) err "bitstack multisig: unknown option: $1 (see: bitstack multisig help)" ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  (( ${#args[@]} >= 2 )) || err "bitstack multisig: needs a quorum and a path, e.g. 'bitstack multisig 2of3 ~/keys'"

  bitstack_require_node_user
  bitstack_require_mainnet multisig
  bitstack_require_network_match
  command -v jq >/dev/null 2>&1 || err "jq is required -- run ./setup.sh first."
  command -v python3 >/dev/null 2>&1 || err "python3 is required -- run ./setup.sh first."

  # -I: never import modules from the caller's directory or environment.
  local result
  result="$(python3 -I "${SCRIPT_DIR}/scripts/multisig-descriptor.py" "${opts[@]}" -- "${args[@]}" 2>&1)" \
    || err "bitstack multisig: ${result}"

  if [[ -z "$output" ]]; then
    output="$(jq -r '.keys | length' <<<"$result")"
    output="multisig-${args[0]%%[!0-9]*}of${output}.txt"
  fi
  [[ ! -d "$output" ]] || err "bitstack multisig: ${output} is a directory; -o needs a file name"
  [[ ! -e "$output" ]] || (( force )) || err "${output} already exists -- choose another with -o, or use -f to overwrite it."

  local container
  container="$(bitstack_bitcoind_container)"
  [[ -n "$container" ]] || err "bitcoind is not running -- run 'bitstack up' first."

  local descriptor rpc checksum address
  descriptor="$(jq -r .descriptor <<<"$result")"
  rpc="$(bitstack_info_rpc "$container" getdescriptorinfo "$descriptor")" \
    || err "bitcoind rejected the descriptor: ${rpc}"
  checksum="$(jq -er .checksum <<<"$rpc")" || err "Unexpected reply from bitcoind: ${rpc}"
  descriptor="${descriptor}#${checksum}"
  rpc="$(bitstack_info_rpc "$container" deriveaddresses "$descriptor" '[0,0]')" \
    || err "bitcoind could not derive an address: ${rpc}"
  address="$(jq -er '.[0][0]' <<<"$rpc")" || err "Unexpected reply from bitcoind: ${rpc}"

  local warning
  while IFS= read -r warning; do
    [[ -z "$warning" ]] || warn "$warning"
  done < <(jq -r '.warnings[]' <<<"$result")

  # Private to this user: the public keys reveal the wallet's whole history.
  ( umask 077; printf '%s\n' "$descriptor" >"$output" ) 2>/dev/null || err "Could not write ${output}"
  chmod 600 "$output"

  ok "Wrote ${output}"
  printf '\nKeys:\n'
  jq -r '.keys[] | "  \(.fingerprint)  \(.path)  \(.file)"' <<<"$result"
  printf '\nFirst receive address:\n  %s\n\n' "$address"
  if (( ${#opts[@]} > 0 )); then
    warn "Sparrow cannot import taproot multisig, and many hardware wallets cannot sign for it. Check yours before using this wallet."
  else
    info "To import in Sparrow: File > Import Wallet > Output Descriptor"
  fi
  info "Check this address on your devices, and test spending a small amount, before sending more."
}

main() {
  local argv=()
  _as_cli_parse_global_flags argv "$@"
  set -- "${argv[@]}"

  # Help must work even if the settings file has a mistake in it.
  case "${1:-}" in ""|help|-h|--help) ;; *) bitstack_load_env ;; esac

  bitstack_require_docker_group

  # Single-node swarm is required for 'docker stack deploy' ('bitstack up').
  # Idempotent and cheap to check, so just done unconditionally here rather
  # than making every command that eventually needs it re-check -- lets
  # ./setup.sh stay a one-shot install step instead of needing a second,
  # docker-group-active login session to finish this itself.
  bitstack_swarm_active || {
    info "Initializing docker swarm"
    docker swarm init >/dev/null 2>&1 || docker swarm init --advertise-addr 127.0.0.1 >/dev/null
  }

  eval "$(AGENTSTACK_CLI_TOOL=bitstack "${BITSTACK_ROOT}/.agentstack/scripts/cli-preamble.sh" "${BITSTACK_ROOT}")"
  debug "provenance HEAD=${AGENTSTACK_CLI_HEAD:-unknown}"

  local cmd="${1:-}"
  case "$cmd" in
    ""|help|-h|--help)
      if [[ -n "${2:-}" ]]; then bitstack_help_topic "$2"; else usage; fi
      ;;
    up)    shift; cmd_up "$@" ;;
    down)  shift; cmd_down "$@" ;;
    restart) shift; cmd_restart "$@" ;;
    reset) shift; cmd_reset "$@" ;;
    info)  shift; cmd_info "$@" ;;
    bitcoin-cli) shift; cmd_bitcoin_cli "$@" ;;
    bitcoind) shift; cmd_bitcoind "$@" ;;
    electrs) shift; cmd_electrs "$@" ;;
    sparrow) shift; cmd_sparrow "$@" ;;
    multisig) shift; cmd_multisig "$@" ;;
    bisq)  shift; cmd_bisq "$@" ;;
    phoenixd) shift; cmd_phoenixd "$@" ;;
    phoenix-cli) shift; cmd_phoenix_cli "$@" ;;
    clightning) shift; cmd_clightning "$@" ;;
    clightning-cli) shift; cmd_clightning_cli "$@" ;;
    *) err "Unknown command: ${cmd}. Try 'bitstack help'" ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then main "$@"; fi
