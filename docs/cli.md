# bitstack CLI

## Stacks

One docker-swarm stack per file in [stacks/](../stacks/):

| File | Deployed as | Services | Command | Needs |
|------|-------------|----------|---------|-------|
| `bitcoind.yml` | `bitstack` | bitcoind, bitcoind-tor | `bitstack bitcoind up` | -- |
| `electrum.yml` | `bitstack-electrum` | electrs, tor | `bitstack electrs up` | bitcoind |
| `clightning.yml` | `bitstack-cln` | lightningd | `bitstack clightning up` | bitcoind |
| `phoenixd.yml` | `bitstack-phoenixd` | phoenixd | `bitstack phoenixd up` | electrum |

- `bitstack up` deploys the first two, in dependency order. The Lightning nodes
  only ever start on their own command.
- `bitstack down` stops all four, dependents first. A new stack must be added to
  `cmd_down`. `bitstack restart` and `reset` cover only the first two.
- `bitcoind.yml` owns the overlay network `bitstack_btc`; the others join it as
  external. Swarm cannot remove a network in use, so the commands that stop
  bitcoind refuse to run while a stack they do not stop is attached.
- Services find each other across stacks by short name (`bitcoind`, `electrs`),
  so those names must stay unique across all the files.
- `bitcoind-tor` and the electrum stack's `tor` are separate containers from the
  same image, and neither depends on the other (see "Tor for bitcoind" below).
- electrs and tor share a stack because tor resolves `electrs` only once, at
  startup, and a recreated electrs service gets a new address.
- electrs and tor used to be in the `bitstack` stack. `bitstack up` and
  `bitstack electrs up`/`down` remove them from there if found
  (`bitstack_remove_combined_electrum`), without restarting bitcoind.
- Every service command (`bitcoind`, `electrs`, `clightning`, `phoenixd`) has
  `up`, `down`, `restart`, and `logs [-f]`, and prints its help when run bare.
  Give a new one the same shape: `bitstack_deploy_<name>` does the work,
  `cmd_<name>_up` wraps it.
- A service's own command-line tool gets a separate top-level command named
  `<name>-cli` (`bitcoin-cli`, `clightning-cli`, `phoenix-cli`).
- Commands that deploy a stack first start what it needs, if its container is
  not running (`bitstack_ensure_bitcoind`, `bitstack_ensure_electrs`). Running
  dependencies are left alone, never upgraded or restarted. Stopping a single
  service does not cascade.
- The files take their variables from the environment (listed at the top of
  each); `bitstack.sh` sets them and builds the images first.

## Settings

`~/.bitstack/.env` holds the user's settings. `bitstack_load_env` reads it on
every invocation except top-level help, and first creates it from
`bitstack_default_env` if it is missing. It never exists in the repo. It is
parsed, not sourced. Unknown keys and bad values are errors, never ignored. The
process environment does not override individual settings. To add a setting, add it to
`bitstack_default_env` and to the `case` in `bitstack_load_env`.

Set `BITSTACK_ENV=/path/to/env` to read another file instead, for one command
or a whole shell. That file must already exist; it is never created. It only
selects the settings: data directories stay the same.

| Key | Values | Default |
|-----|--------|---------|
| `BTC_NETWORK` | `mainnet`, `testnet` (testnet3), `regtest` | `mainnet` |

- `bitstack_set_network` derives everything that depends on the network: data
  directories, ports, and each daemon's name for the network.
- Mainnet data stays in `~/.bitcoin`, `~/.phoenix`, and `~/.bitstack/*`. Test
  networks keep all theirs in `~/.bitstack/<network>/`, so `reset` on one
  cannot touch mainnet. Paths elsewhere in this document are the mainnet ones.
- One network runs at a time. Commands that deploy, query, or delete refuse to
  run if the deployed bitcoind is on another network
  (`bitstack_require_network_match`); `down`, `restart`, and `logs` still work.
- P2P ports are each network's usual ones. RPC (8332) and Electrum (50001) are
  the same on all.
- `bisq` and `multisig` only support mainnet, `phoenixd` mainnet and testnet.
- Bitcoin Core 32 warns that testnet3 is deprecated and will be removed in an
  upcoming release. `bitstack up` always builds the latest Core, so `testnet`
  will break then. phoenixd 0.9.5 has no testnet4 to move to.
- On regtest, electrs waits until bitcoind leaves initial block download, which
  needs at least one freshly mined block.

## Commands

Two entry points at the repo root, replacing the old `deploy-bitcoin-node.sh`:

- **`./setup.sh`** -- one-time (re-runnable) dependency install: apt prereqs
  (including `jq`, used to patch Sparrow's config), docker-ce. Does NOT
  build any docker images -- that is `bitstack up`'s job -- does NOT
  initialize the docker swarm -- that is also `bitstack.sh`'s job, on every
  invocation (see below) -- and does NOT install Sparrow -- that is
  `bitstack sparrow`'s job, on its own first run. Not a subcommand CLI --
  just run it directly. Also symlinks `bitstack.sh` to
  `/usr/local/bin/bitstack` (`sudo ln -sf`) so the bare `bitstack` command
  below works from anywhere; idempotent, and always resolves to the sibling
  `bitstack.sh` next to `setup.sh` (the canonical local repo, when the human
  runs it). Adds the invoking user to the `docker` group if not already a
  member (checked independently of install, so a re-run still catches it) --
  a membership just added is stale in the current login session (the kernel
  reads groups at login) -- setup.sh warns and tells the human to log out
  and back in, or run `newgrp docker`, before using `docker` or `bitstack`
  commands.

- **`bitstack.sh`** (bare command: `bitstack`, wired up by `./setup.sh`) --
  runtime control of the docker-swarm stacks (see "Stacks" below), built to
  [.agentstack/docs/cli-conventions.md](../.agentstack/docs/cli-conventions.md)
  (single entrypoint + subcommand dispatch, external help files, tagged
  output via `.agentstack/scripts/lib/cli-log.sh`, the shared `cli-preamble.sh`
  provenance hook). Every `docker` call in this codebase runs bare, no
  `sudo` -- **agents and contributors should assume the invoking user is
  always an active member of the `docker` group**, the same assumption
  `setup.sh` establishes (see above). `main()` enforces this itself, near
  the top, before dispatching to any subcommand: `bitstack_require_docker_group`
  (in `scripts/bitstack-common.sh`) checks `id -nG` and fails with a
  copy-paste fix (`newgrp docker`, or log out and back in) if the invoking
  process isn't an active member, rather than letting a bare `docker` call
  fail confusingly deeper in some subcommand. Immediately after that check,
  `main()` also initializes the single-node swarm `docker stack deploy`
  needs (`bitstack_swarm_active`; `docker swarm init`) if it isn't already
  running -- idempotent, so it costs nothing on every later invocation, and
  keeps `setup.sh` a true one-shot install step instead of needing a second,
  docker-group-active login session to finish this itself. Commands:
  - `bitstack up` -- builds the `local/bitcoind`, `local/electrs`, and
    `local/tor` images (bitcoind/electrs GPG+SHA256 verified; tor is
    Debian's apt package), tagged by resolved version, skipping the build
    when a tag is already present locally. Then prepares `~/.bitcoin`,
    `~/.bitstack/electrs-db`, and `~/.bitstack/onion` (plain host
    directories, bind-mounted into the containers -- not docker volumes --
    so they're as visible/backupable as `~/.bitcoin` is) and deploys the
    bitcoind and electrum stacks (idempotent). Also waits for the `tor` service to publish its
    hidden service and caches the onion address, but does not print it (it
    is sensitive); use `bitstack electrs show`.
    electrs 0.12+ needs Bitcoin Core 31+ with the REST API on; `bitcoind.yml`
    passes that and a higher `-rpcmaxconnections` as bitcoind arguments, so
    they apply whatever `~/.bitcoin/bitcoin.conf` says. The electrs index
    lives in `~/.bitstack/electrs-db/bindex`; an index left by 0.11 or older
    in `~/.bitstack/electrs-db/bitcoin` is unused and can be deleted.
  - `bitstack down` -- stop all stacks: phoenixd, clightning, electrum, then
    bitcoind; node and wallet data is left in place
  - `bitstack restart` -- stop the electrum and bitcoind stacks, then
    `bitstack up`. Refuses to run while clightning or phoenixd is up, since
    `up` would not start them again.
  - `bitstack reset` -- stop the electrum and bitcoind stacks (refuses like
    `restart`), remove `~/.bitstack/electrs-db`, and DELETE `~/.bitcoin/*`. Requires two interactive confirmations
    before deleting `blocks/`, `chainstate/`, or `wallets/` (or
    `-f/--force` to skip, for scripted use). Does NOT remove
    `~/.bitstack/onion` -- the onion address stays stable across resets.
  - `bitstack info` -- read-only status summary: bitcoind validation %,
    blocks/headers, connections, mempool, disk usage and node warnings;
    electrs indexing %; tor state (never the onion address). electrs progress
    comes from its log, falling back to `blockchain.headers.subscribe` on port
    50001 only when the log has no answer and bitcoind is synced: electrs only
    answers between index batches, and 0.12 unwraps its tip header, so a
    request queued before anything is indexed could crash it. The indexing %
    is by block count, so early (small) blocks pass faster than later ones.
    Exits 0 even if a service is down or still starting; nonzero only if the
    bitcoind stack is not deployed.
  - `bitstack bitcoin-cli [args...]` -- run `bitcoin-cli` inside the running
    bitcoind container (`docker exec`, same datadir as the node, so cookie
    auth just works). All arguments are forwarded verbatim to `bitcoin-cli`;
    unlike the other subcommands this one does NOT intercept a bare `help`
    argument, since `bitcoin-cli help` is itself a real RPC command. Use
    `bitstack help bitcoin-cli` for this wrapper's own help. stdout is
    captured and checked with `jq empty`; when it's valid JSON it's
    reformatted with `jq .`, otherwise it's printed exactly as bitcoin-cli
    produced it (plain-text `help`, unquoted scalar strings like a block
    hash, etc. all aren't valid JSON on their own). stderr (RPC errors,
    connection failures) is never touched, and bitcoin-cli's own exit code
    is preserved.
  - `bitstack bitcoind up|down|restart` -- the same for the bitcoind stack
    alone. `down` and `restart` refuse to run while any other stack is up.
  - `bitstack bitcoind logs [-f|--follow]` -- print (or, with `-f`, stream)
    the `bitcoind` service's docker logs (`docker service logs`).
  - `bitstack bitcoind config` -- print `~/.bitcoin/bitcoin.conf`, the
    config the running node was deployed with (bind-mounted into the
    bitcoind container, so this just `cat`s the host copy).
  - `bitstack electrs` -- with no further subcommand, prints
    `bitstack help electrs`.
  - `bitstack electrs up|down|restart` -- the same for the electrum stack
    (electrs and tor) alone. Allowed while phoenixd is running; it reconnects
    once electrs is back.
  - `bitstack electrs logs [-f|--follow]` -- same as `bitstack bitcoind
    logs`, for the `electrs` service.
  - `bitstack electrs show` -- print the onion address publishing electrs'
    Electrum RPC port (50001), querying the running `tor` service and
    caching it to `.bitstack-onion` (gitignored, machine-local) for
    `bitstack sparrow` to read later, including from a host that does not
    run the stack itself.
  - `bitstack electrs rotate-onion [-f|--force]` -- scale the `tor` service to 0,
    wipe `~/.bitstack/onion`, scale it back to 1 so Tor generates a
    brand-new v3 address, then cache the new address like `bitstack
    up`/`bitstack electrs show` do, without printing it (only `bitstack
    electrs show` prints the address). Irreversible (the old address stops
    resolving once its key is gone); prompts for confirmation unless
    `-f`/`--force`.
  - `bitstack electrs set key <private_key>` -- same stop/wipe/restart
    cycle, but writes a specific Tor v3 private key into
    `~/.bitstack/onion` instead of letting Tor generate one, so the
    resulting `.onion` address is one already under the caller's control
    (restoring a prior identity, a vanity address from a tool like
    `mkp224o`, etc.). Accepts the `ED25519-V3:<base64>` form (Tor's
    `ADD_ONION` control-command format, also what most vanity-address
    generators emit) or the bare base64 of the same 64 raw bytes. Only the
    secret key file is written -- Tor derives the matching public key and
    `.onion` hostname from it itself on next start, the same code path
    used for a freshly generated key. `rotate-onion` and `set key` both reuse
    the already-built `local/tor` image (via `docker run --entrypoint sh
    ... find/cp`) to touch `~/.bitstack/onion`, so neither needs an extra
    pull or build.
  - `bitstack sparrow [local|onion]` -- install Sparrow (host GUI wallet)
    into `/opt/sparrow` if not already present, verifying the release
    tarball via GPG signature + SHA256 manifest (updated on a later run once a
    newer release exists, tracked in `/opt/sparrow/.bitstack-version`; seeding `~/.sparrow/config` from `sparrow-config.json`
    on that first install only), then launch it, patching
    `~/.sparrow/config`'s server fields (via `jq`) to point at either the
    local electrs (`tcp://127.0.0.1:50001`) or the onion endpoint. With no
    argument, auto-detects by checking whether something is listening on
    `127.0.0.1:50001` -- local when electrs is co-resident with the caller,
    onion otherwise. Whichever target is used -- explicit or auto-detected
    -- is verified live before the config is touched (`local` via a real
    TCP probe, `onion` via the running `tor` service or the last cached
    address); an explicit target that fails its own check errors out
    immediately rather than silently writing a dead address, and
    auto-detect errors out too if neither is reachable. Onion connections
    need no manual proxy setup: Sparrow starts its own bundled Tor client
    when the server URL is a `.onion` address. The launch message does not
    print the onion address. Also patches `theme` on
    every launch to match the desktop's
    light/dark setting (`bitstack_detect_os_theme`: GNOME's `color-scheme`
    gsetting, falling back to checking `gtk-theme` for "dark"; left
    untouched if neither is available) -- Sparrow's own `Theme` enum is a
    fixed `LIGHT`/`DARK` choice with no OS-following of its own.

  `sparrow-config.json` seeds `~/.sparrow/config` on first install with
  `hideAmounts: true`, `bitcoinUnit: SATOSHIS`, `exchangeSource: NONE`,
  `feeRatesSource: ELECTRUM_SERVER` (fee estimates from the connected
  node's own mempool/recent-blocks view, not a third-party API), and
  `blockExplorer: http://none` (Sparrow's own sentinel URL for "disabled",
  per its `BlockExplorer.NONE` enum value) -- verified against Sparrow
  2.5.3's actual source (`io.Config`, `net.{BlockExplorer,ExchangeSource,
  FeeRatesSource}`, `drongo.BitcoinUnit`), the version `BITSTACK_SPARROW_
  FALLBACK` currently matches. `theme` is deliberately left out of this
  seed file -- runtime detection on every launch (above) is the sole
  source of truth for it.

  - `bitstack multisig <M>of<N> <path>... [-o FILE] [-f] [--taproot]` --
    combine hardware wallet key exports (files, or a directory scanned
    non-recursively) into a one-line BIP-389 descriptor file (mode 0600).
    `scripts/multisig-descriptor.py` (stdlib-only, no node access) parses and
    assembles; the running bitcoind validates the result, computes the
    checksum (`getdescriptorinfo`), and derives the first address
    (`deriveaddresses`). No wallet is created in bitcoind. Parser rules:
    - Reads Coldcard's multisig (`ccxp-*.json`) and generic JSON exports, JSON
      objects pairing a key with its path and fingerprint (Electrum, Keystone,
      Caravan), and any text with `[fingerprint/path]xpub` (BIP-129 key
      records, descriptors). The outermost JSON fingerprint wins: Coldcard's
      generic export nests a child-key `xfp` beside each key.
    - Ypub/Zpub and other SLIP-132 forms become xpub, which bitcoind requires.
    - Uses `m/48h/0h/<account>h/2h` (`3h` for taproot). Other multisig paths
      are used with a warning; single-signature paths (44/49/84/86) are
      refused, as is a key whose depth or last step contradicts its path.
    - Refuses files holding extended private keys, and never echoes contents.
    - Keys are sorted by fingerprint, so output does not depend on file names.
    `wsh(sortedmulti())` is the default because Sparrow (2.5.5 and later)
    rejects any `tr()` descriptor with a script tree and has no taproot
    multisig wallet type. `--taproot` writes `tr(H,sortedmulti_a())`, where H
    is the BIP-341 unspendable point, so only the script path can spend.
    Revisit the default if Sparrow adds support.

  - `bitstack bisq` -- install Bisq (host GUI app, a decentralized P2P
    bitcoin exchange) into `/opt/bisq` if missing or outdated, verifying
    the downloaded `.deb` release asset via its own detached GPG signature
    (Bisq signs each binary individually -- no signed manifest like
    Sparrow's) against the signing key fetched from bisq.network
    (independent of GitHub, same reasoning as Sparrow's keybase.io fetch).
    The `.deb` is extracted with `dpkg -x` rather than installed via
    `dpkg -i`/`apt` -- no system package registration, matching Sparrow's
    self-contained-under-`/opt` approach -- and its own bundled desktop
    entry is copied as-is (it already has correct absolute `Exec`/`Icon`
    paths for `/opt/bisq`). Before launching, idempotently ensures the
    shared `bitcoin.conf` -- the same file bitcoind and electrs both use --
    has `peerbloomfilters=1` (Bisq's SPV wallet needs it; `server=1`,
    `listen=1`, `prune=0` are already required by electrs and already in
    `app_config/bitcoin.conf`), appending it to a previously-deployed
    config that predates this setting and warning that `bitstack restart`
    is needed to apply it if bitcoind is currently running; a no-op with a
    pointer to `bitstack up` if no `bitcoin.conf` has been deployed at all
    yet. Unlike `bitstack sparrow`, this has no dependency on the stack
    being up or on electrs at all -- Bisq talks to bitcoind directly over
    the Bitcoin P2P port (8333, already published to the host by
    `bitcoind.yml`) for its own SPV wallet, and runs its own trading
    network over its own bundled Tor client. (`bitstack sparrow` itself
    still requires electrs running first -- unchanged by this command.)

  - `bitstack clightning up` -- deploy a Core Lightning (lightningd) node
    (the signed static release, with `bitcoin-cli` from the running bitcoind
    image) against the local bitcoind, as its own separate docker-swarm stack
    (`clightning.yml`) joining the overlay network `bitcoind.yml` already
    created. Unlike `bitstack sparrow`/`bitstack bisq` (host GUI
    apps installed under `/opt`), this is a dockerized service built the
    same way as `bitstack up`'s images (`bitstack_ensure_image`, tagged by
    resolved version) -- but deliberately **not** part of `bitstack up`
    itself, so it only starts on this explicit command, never as a side
    effect of any other one. Starts bitcoind first if it is not
    running -- lightningd reaches bitcoind over
    `bitcoind:8332` RPC and the shared `~/.bitcoin/.cookie` (read-only
    bind mount, same pattern as electrs). Its own node data (HSM seed,
    channel state) lives in `~/.bitstack/clightning`, a host bind mount
    like `~/.bitcoin`/`~/.bitstack/electrs-db` -- stable across
    `bitstack clightning down`/`restart`. Subcommands: `down` (stop just
    this stack; bitcoind/electrs/tor untouched), `restart`, `logs
    [-f|--follow]`.
  - `bitstack clightning-cli [args...]` -- passthrough to `lightning-cli`
    inside the running lightningd container. Like `bitstack bitcoin-cli`, it
    does not intercept `help`, which is a real `lightning-cli` command.
  - `bitstack phoenixd up` -- deploy ACINQ's phoenixd as its own swarm stack
    (`phoenixd.yml`), the same way as
    `bitstack clightning up`: never started by `bitstack up`, and joined to the
    bitcoind stack's overlay network. Subcommands:
    `down`, `restart`, `logs [-f|--follow]`. `~/.phoenix` is mounted as its
    data dir and kept across `down`/`restart`.
    - Does not wait for electrs to answer before deploying: phoenixd retries every few seconds, and opens
      its API only once connected to electrs (hence the longer wait for the API
      after a cold start).
    - No ports are published. The HTTP API listens on the container's
      loopback only; use `bitstack phoenix-cli`.
    - phoenixd writes `seed.dat` before showing its first-run prompts, and a
      service has no terminal to answer them. So the stack passes
      `--agree-to-terms-of-service`, and `bitstack phoenixd up` asks for the
      confirmation itself when `~/.phoenix/seed.dat` does not exist.
    - `--words=<seed_name>` writes `seed.dat` from the first line of pass entry
      `bitstack/phoenixd/<seed_name>` before deploying; phoenixd uses an
      existing `seed.dat` as is. A missing entry is offered to be added with
      `pass insert`. The words are checked first (`scripts/bip39-check.py`),
      because phoenixd would restart forever on an invalid seed. An existing
      `seed.dat` is never replaced: the same seed is a no-op, a different one
      an error. The words must never reach a command line or the output.
    - `--words` with no name (or an empty one) uses `bitstack/<network>/seed0`,
      where the network is `BTC_NETWORK` (see "Settings"). If that
      entry is missing on testnet, phoenixd generates the seed as usual and
      `bitstack_export_phoenixd_seed` copies it from `seed.dat` to pass after
      the deploy; bitstack has no seed generator of its own. On mainnet a
      generated seed SHALL NEVER be stored in pass; the user is asked for one.
    - The network is passed to phoenixd as `--chain`. phoenixd has no regtest,
      so `phoenixd up` refuses it.
    - Two instances must never share a wallet: the stack runs one replica in
      the whole swarm, and replaces it stop-first. Swarm has no hard cap, so
      never `docker service scale` it; `bitstack phoenixd up` sets it back to
      one. `down` waits for the container to exit (not just the service), and deploying is refused while a
      `phoenixd` container from the older foreground version is running.
    - phoenixd's `--electrum-server` only supports TLS with a trusted
      certificate, and electrs only speaks plain TCP, so
      `phoenixd-entrypoint.sh` runs `socat` on the container's loopback to
      terminate TLS and forward to `electrs:50001`. Its certificate is signed
      by a throwaway CA created and trusted in that image only. Bump
      `BITSTACK_PHOENIXD_IMAGE_REVISION` when changing the image.
  - `bitstack phoenix-cli [args...]` -- passthrough to `phoenix-cli` inside
    the running phoenixd container. Only a bare `help` is intercepted, since
    phoenix-cli has `--help` but no `help` command.

Terminal help: `bitstack help`, `bitstack <command> help`, or
`bitstack help <command>` -- see `docs/help/bitstack*.txt`.
Keep those files short, in the iotstack style: title, 1-3 line intro,
`Usage:`, then only the sections that apply (`Commands:`, `Arguments:`,
`Options:`, `Examples:`, `Notes:`). Implementation detail belongs in this
file, not in terminal help.

Shared config (`BITSTACK_NODE_USER`, `BITSTACK_BITCOIN_DIR`, `BITSTACK_STACK_NAME`,
version resolution, stack-state helpers, onion-hostname/local-reachability
helpers) lives in [scripts/bitstack-common.sh](../scripts/bitstack-common.sh),
sourced by both entry points.

Per-app files -- the Dockerfiles, their config/entrypoint inputs, and the
Sparrow seed config -- live under [app_config/](../app_config/):
`bitcoind.Dockerfile`, `electrs.Dockerfile`, `tor.Dockerfile`,
`tor-entrypoint.sh`, `torrc`, `bitcoin.conf`, `sparrow-config.json`,
`clightning.Dockerfile`, `phoenixd.Dockerfile`, `phoenixd-entrypoint.sh`.
`bitstack_require_siblings` (in `scripts/bitstack-common.sh`) checks that the
files in one of the `BITSTACK_*_SIBLINGS` lists exist. There is one list per
stack, plus one for Sparrow, so a command never depends on files it does not
use.

## Tor for bitcoind

The `bitcoind-tor` service in `bitcoind.yml` is a SOCKS proxy (port 9050, not
published to the host) that bitcoind uses only for `.onion` peers
(`-onion=bitcoind-tor:9050`). IPv4/IPv6 peers are still connected to directly,
so this does not hide the node's IP address. It is outbound only: `-listenonion=0`
because an inbound onion service needs access to tor's control port. It runs
the `local/tor` image with its own arguments, not `torrc` or
`tor-entrypoint.sh`, and keeps no state across restarts.

bitcoind resolves `bitcoind-tor` at startup and exits if it cannot, so after a
deploy or reboot it may restart a few times until that container is running.

`-v2transport=1` pins BIP-324 encrypted P2P on. Core falls back to v1 for peers
that do not support v2 and has no option to refuse them. Bisq's bitcoinj wallet
only speaks v1, so rejecting v1 peers would break `bitstack bisq`. To count
peers by transport:

    bitstack bitcoin-cli getpeerinfo | jq -r '.[] | [.network, .transport_protocol_type] | @tsv' | sort | uniq -c

## Tor hidden service

The `tor` service in `electrum.yml` publishes electrs' Electrum RPC port
(50001) as a Tor v3 hidden service, so a remote Sparrow can reach the node
without any firewall port-forwarding. It has no published ports of its own --
only outbound access to the Tor network plus the `btc` overlay network to
reach `electrs:50001`. The hidden-service private key lives in
`~/.bitstack/onion` on the host (a bind mount, not a docker volume),
keeping the onion address stable across `bitstack up`/`down`/`reset`; use
`bitstack electrs rotate-onion` or `bitstack electrs set key` to change it
deliberately (see above).

`torrc` (`/etc/tor/torrc` in the image) sets `SocksPort 0`: this daemon only
*publishes* the hidden service, it does not proxy outbound connections for
anyone. Clients reach the onion address with their own Tor client -- for
Sparrow specifically, its bundled Tor starts automatically the moment its
configured server is a `.onion` address (see `bitstack sparrow` above), no
separate `SocksPort`/proxy configuration needed.

`tor-entrypoint.sh` runs as root (no `USER` in `tor.Dockerfile`) and chowns
`/var/lib/tor` -- including the bind-mounted `~/.bitstack/onion` -- to
`debian-tor` before exec'ing `tor`. Tor fixes `DataDirectory` ownership
itself when started as root, but treats a `HiddenServiceDir` it doesn't
already own as a hard security error and refuses to fix it, so this chown
runs on every container start regardless of what the host-side directory
was already owned by.

Both scripts must run as the configured node user (`BITSTACK_NODE_USER`,
defaults to the invoking user), never as root. `setup.sh` still calls
`sudo` for its own privileged steps (apt, docker-ce install, `usermod`);
`bitstack.sh` runs `docker` bare, no `sudo` -- see the docker-group note
near the top of this file.
