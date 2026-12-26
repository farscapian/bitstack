# bitcoin-cli comes from the image the running bitcoind service uses:
# lightningd's bcli plugin runs it for every call to the node.
ARG BITCOIND_IMAGE
FROM ${BITCOIND_IMAGE} AS bitcoind

# ---- verify + extract the signed static release ----
FROM debian:trixie-slim AS build
ARG CLIGHTNING_VERSION
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates git gnupg wget xz-utils && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/cln
RUN set -eux; \
    base="https://github.com/ElementsProject/lightning/releases/download/${CLIGHTNING_VERSION}"; \
    tarball="clightning-${CLIGHTNING_VERSION}-static-amd64.tar.xz"; \
    sums="SHA256SUMS-${CLIGHTNING_VERSION}"; \
    wget -q "${base}/${tarball}" "${base}/${sums}" "${base}/${sums}.asc"; \
    # import the Core Lightning maintainer keys and verify the checksum file
    git clone --depth=1 --branch "${CLIGHTNING_VERSION}" \
      https://github.com/ElementsProject/lightning src; \
    gpg --import src/contrib/keys/*.txt; \
    gpg --verify "${sums}.asc" "${sums}"; \
    # verify the tarball against the now-trusted checksums
    grep " ${tarball}\$" "${sums}" | sha256sum -c -; \
    mkdir /out; \
    tar -xJf "${tarball}" -C /out

# ---- runtime ----
FROM debian:trixie-slim
ARG UID=1000
ARG GID=1000
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
      && rm -rf /var/lib/apt/lists/* \
      && groupadd -g "${GID}" lightning \
      && useradd -u "${UID}" -g "${GID}" -m -s /usr/sbin/nologin lightning
COPY --from=bitcoind /usr/local/bin/bitcoin-cli /usr/local/bin/
# The whole tree: lightningd finds its subdaemons and plugins under
# libexec/c-lightning/ relative to its own path.
COPY --from=build /out/usr/local /usr/local
USER lightning
EXPOSE 9735
ENTRYPOINT ["lightningd"]
