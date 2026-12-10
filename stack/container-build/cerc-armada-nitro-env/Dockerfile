# cerc/armada-nitro-env:local -- built with BuildKit (build.sh sets DOCKER_BUILDKIT=1).
#
# The build is split so a change to one upstream source's pin rebuilds only that
# source, and a byte change to env/sources.lock.json that does not change any pin
# rebuilds nothing:
#   - `toolchain`          the shared base (Debian + git/jq/python/just/foundry/node/yarn).
#   - `src-<name>`         one stage per env/sources.lock.json sources[] entry; its repo
#                          and commit come in as build ARGs (build.sh reads them from the
#                          lock with jq), so its layers are keyed only by that source's pin.
#   - `circuits`          Armada's pinned circuit build, keyed only by the armada-circuits
#                          ARGs (a lock file synthesised from them), never by lock bytes.
#   - `contracts`          this repo's Foundry inputs only + `forge build`, so env/ churn
#                          does not recompile contracts.
#   - `solc-pool`          solc 0.8.31, the compiler of env/armada-sol/PoolSol.sol.
#   - final                copies each /src/<name>, merges the HOME caches the stages
#                          populated, the contracts build and the circuits, verifies pins.
#
# Build context: the repository root; .dockerignore excludes out/, cache/,
# broadcast/, deployments/ and any node_modules/. Two additional named BuildKit contexts
# (build.sh's `--build-context`) bring in local-only dev artifacts that have no public host yet:
# `circuits-owned` (armada-circuits' owned-shape release dir, used by the `circuits` stage) and
# `armada-sdk-release` (a directory holding the packed @armada/sdk tarball, used by
# `src-armada-poc`) -- see env/sources.lock.json's `armada-circuits-owned`/`armada-sdk` entries.

# ============================ toolchain ====================================
FROM debian:bookworm AS toolchain

# Toolchain: git, jq, python3, curl, ca-certificates.
RUN set -e \
  && apt-get update \
  && apt-get install -y --no-install-recommends git jq python3 curl ca-certificates
# 'just' command runner (required by staking-modules/ repos).
RUN set -e \
  && curl -sL https://github.com/casey/just/releases/download/1.58.0/just-1.58.0-x86_64-unknown-linux-musl.tar.gz -o /tmp/just.tar.gz \
  && H=$(sha256sum /tmp/just.tar.gz) && test "${H%% *}" = "4a5cc2f53e6f0f8c59092a6cc38291eb729d46a7dd95d3ae582008881b84931d" \
  && tar xzf /tmp/just.tar.gz \
  && mv just /usr/local/bin/just \
  && chmod +x /usr/local/bin/just \
  && rm -f /tmp/just.tar.gz

# Home for root, so the foundryup bootstrap and the Foundry toolchain land in /root/.foundry/bin.
ENV HOME=/root

# Foundry toolchain via foundryup: pin v1.8.3.
RUN set -e \
  && curl -sL https://raw.githubusercontent.com/foundry-rs/foundryup/HEAD/foundryup-init.sh | bash
RUN set -e \
  && /root/.foundry/bin/foundryup -i v1.8.3

# Put the Foundry toolchain (forge, cast, anvil, chisel) on the default PATH.
ENV PATH=/root/.foundry/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Upstream projects pin solc 0.6/0.7; Foundry 1.8's dynamic test linking generates helpers
# those compilers reject. The image never runs upstream tests, so it is off everywhere.
ENV FOUNDRY_DYNAMIC_TEST_LINKING=false

# Node 22 LTS + corepack-enabled yarn 4.9.2.
RUN set -e \
  && curl -fsSL https://deb.nodesource.com/setup_22.x | bash
RUN set -e \
  && apt-get update \
  && apt-get install -y nodejs
RUN set -e \
  && corepack enable \
  && corepack prepare yarn@4.9.2 --activate

# The HOME caches the source stages populate (Yarn's global cache, svm-rs' solc
# store, hardhat's compilers). Created empty here so every `FROM toolchain` stage
# -- and the final image -- can `COPY --from` them uniformly, even from a stage
# that populated none of them.
RUN mkdir -p /root/.svm /root/.yarn/berry /root/.cache/hardhat-nodejs

# Generic clone step shared by every source stage.
COPY stack/container-build/cerc-armada-nitro-env/clone-source.sh /clone-source.sh
RUN chmod +x /clone-source.sh

# ============================ source stages ================================
# Each stage clones one env/sources.lock.json sources[] entry at its pinned
# commit (ARGs, asserted non-empty by clone-source.sh) and runs that project's
# own install/build. `forge build` fills /root/.svm; `yarn install` fills
# /root/.yarn/berry; `npx hardhat compile` fills /root/.cache/hardhat-nodejs.

# stablecoin-evm: CI=true makes its prepare script (setup.sh) exit before it
# invokes foundryup (the nightly), keeping forge at v1.8.3.
FROM toolchain AS src-stablecoin-evm
ARG SRC_STABLECOIN_EVM_REPO
ARG SRC_STABLECOIN_EVM_COMMIT
RUN /clone-source.sh "$SRC_STABLECOIN_EVM_REPO" "$SRC_STABLECOIN_EVM_COMMIT" stablecoin-evm
RUN cd /src/stablecoin-evm && CI=true yarn install --ignore-engines
RUN cd /src/stablecoin-evm && forge build

# evm-cctp-contracts: vendors OpenZeppelin via git submodule; forge build alone.
FROM toolchain AS src-evm-cctp-contracts
ARG SRC_EVM_CCTP_CONTRACTS_REPO
ARG SRC_EVM_CCTP_CONTRACTS_COMMIT
RUN /clone-source.sh "$SRC_EVM_CCTP_CONTRACTS_REPO" "$SRC_EVM_CCTP_CONTRACTS_COMMIT" evm-cctp-contracts
RUN cd /src/evm-cctp-contracts && forge build

# aave-v3-origin: vendors OpenZeppelin via git submodule; forge build alone.
FROM toolchain AS src-aave-v3-origin
ARG SRC_AAVE_V3_ORIGIN_REPO
ARG SRC_AAVE_V3_ORIGIN_COMMIT
RUN /clone-source.sh "$SRC_AAVE_V3_ORIGIN_REPO" "$SRC_AAVE_V3_ORIGIN_COMMIT" aave-v3-origin
RUN cd /src/aave-v3-origin && forge build

# lido-core: node_modules feeds foundry.toml's `libs`, so yarn install precedes forge build.
FROM toolchain AS src-lido-core
ARG SRC_LIDO_CORE_REPO
ARG SRC_LIDO_CORE_COMMIT
RUN /clone-source.sh "$SRC_LIDO_CORE_REPO" "$SRC_LIDO_CORE_COMMIT" lido-core
RUN cd /src/lido-core && yarn install --immutable
RUN cd /src/lido-core && forge build

# armada-poc: foundry.toml lists node_modules, so npm ci precedes forge build; it
# additionally needs `npx hardhat compile`.
FROM toolchain AS src-armada-poc
ARG SRC_ARMADA_POC_REPO
ARG SRC_ARMADA_POC_COMMIT
RUN /clone-source.sh "$SRC_ARMADA_POC_REPO" "$SRC_ARMADA_POC_COMMIT" armada-poc
RUN cd /src/armada-poc && npm ci
# @armada/sdk: armada-poc's own package.json pins an older commit
# (github:ship-armada/armada-sdk#555621f4...) than the Wave 3 cutover's owned-shape/shielded-
# fee-note work PLUS the contract-owned transact() output note API (`ownedNpk`,
# `ContractOwnedOutputRequest`, `encodeDepositBinding`/`verifyDepositBinding`)
# AdjudicatorSol.depositFromNote needs (armada-sdk @ w3-sdk-32-shapes-and-shielded-fees,
# c5a42e7, env/sources.lock.json's `armada-sdk` entry), which isn't pushed to any remote yet.
# It arrives the same way the owned circuits below do: a local BuildKit additional build
# context (`armada-sdk-release`, build.sh), packed with `npm pack` (exactly what a real
# publish would ship, per armada-sdk's own package.json `files` allowlist) and installed over
# the git-pinned copy `npm ci` just fetched. `--no-save` touches only node_modules/@armada/sdk,
# never armada-poc's own package.json/package-lock.json -- every gate script that imports
# `@armada/sdk` (armada-sol-scenario, armada-charter-lifecycle) gets it directly, never
# armada-poc's own package.json version.
COPY --from=armada-sdk-release armada-sdk-c5a42e7.tgz /tmp/armada-sdk-c5a42e7.tgz
RUN cd /src/armada-poc && npm install --no-save /tmp/armada-sdk-c5a42e7.tgz && rm -f /tmp/armada-sdk-c5a42e7.tgz
RUN cd /src/armada-poc && forge build
RUN cd /src/armada-poc && npx hardhat compile

# community-staking-module: yarn install + forge build, then the E12 slice 1
# offline setup. (a) `checkout -B develop` resets the stale develop branch (fetched
# at its old HEAD) onto the pinned commit, so lido's step-0135 `git clone -b develop`
# (redirected to the local copy by the final image's system git url.insteadOf) lands
# on the pin. (b) CSM vendors its own Yarn (.yarnrc.yml yarnPath) and leaves
# enableGlobalCache at its Yarn-4 default (true), so `just deps` populates
# /root/.yarn/berry/cache; running it once here, with network and HOME=/root fixed,
# lets a fresh clone's `just deps` at job time reuse those archives offline.
FROM toolchain AS src-community-staking-module
ARG SRC_COMMUNITY_STAKING_MODULE_REPO
ARG SRC_COMMUNITY_STAKING_MODULE_COMMIT
RUN /clone-source.sh "$SRC_COMMUNITY_STAKING_MODULE_REPO" "$SRC_COMMUNITY_STAKING_MODULE_COMMIT" community-staking-module
RUN cd /src/community-staking-module && yarn install --immutable
RUN cd /src/community-staking-module && forge build
RUN git -C /src/community-staking-module checkout -B develop
RUN cd /src/community-staking-module && just deps

# metalex-cybercorps-contracts: MetaLeX's CyberAgreementRegistry/RoundManager/DealManager
# protocol (env/reconciler/modules/metalex.py). env/reconciler/metalex_deploy/
# ArmadaNitroFixturenetDeploy.s.sol -- this repo's own fixturenet-agnostic bootstrap +
# deploy script, never part of this repo's own forge project -- is copied into the cloned
# checkout's script/ directory before the build, so it compiles into the same /root/.svm
# cache this stage already populates; forge build alone otherwise.
FROM toolchain AS src-metalex-cybercorps-contracts
ARG SRC_METALEX_CYBERCORPS_CONTRACTS_REPO
ARG SRC_METALEX_CYBERCORPS_CONTRACTS_COMMIT
RUN /clone-source.sh "$SRC_METALEX_CYBERCORPS_CONTRACTS_REPO" "$SRC_METALEX_CYBERCORPS_CONTRACTS_COMMIT" metalex-cybercorps-contracts
COPY env/reconciler/metalex_deploy/ArmadaNitroFixturenetDeploy.s.sol /src/metalex-cybercorps-contracts/script/armada-nitro-fixturenet-deploy.s.sol
RUN cd /src/metalex-cybercorps-contracts && forge build

# ============================ circuits =====================================
# Armada's circuit build (docs/tasks/E9-operability.md): fetched, verified and
# extracted once, here. Keyed ONLY by the armada-circuits pins (ARGs): a lock file
# is synthesised from them, and just the fetch code (env/reconciler/modules/
# _circuits.py + its imports) is copied, so a byte change elsewhere in
# env/sources.lock.json or the reconciler does not rebuild this stage. Jobs call
# the same module's verify() against the circuits baked in here -- never download.
FROM toolchain AS circuits
ARG ARMADA_CIRCUITS_REPO
ARG ARMADA_CIRCUITS_TAG
ARG ARMADA_CIRCUITS_TARBALL_SHA256
ARG ARMADA_CIRCUITS_SUMS_SHA256
RUN test -n "$ARMADA_CIRCUITS_REPO" && test -n "$ARMADA_CIRCUITS_TAG" \
  && test -n "$ARMADA_CIRCUITS_TARBALL_SHA256" && test -n "$ARMADA_CIRCUITS_SUMS_SHA256"
COPY env/reconciler/__init__.py /src/armada-nitro/env/reconciler/__init__.py
COPY env/reconciler/context.py /src/armada-nitro/env/reconciler/context.py
COPY env/reconciler/modules/__init__.py /src/armada-nitro/env/reconciler/modules/__init__.py
COPY env/reconciler/modules/_circuits.py /src/armada-nitro/env/reconciler/modules/_circuits.py
RUN jq -n \
      --arg repo "$ARMADA_CIRCUITS_REPO" \
      --arg tag "$ARMADA_CIRCUITS_TAG" \
      --arg tarball "$ARMADA_CIRCUITS_TARBALL_SHA256" \
      --arg sums "$ARMADA_CIRCUITS_SUMS_SHA256" \
      '{"armada-circuits":{"repo":$repo,"tag":$tag,"tarballSha256":$tarball,"sumsFileSha256":$sums}}' \
      > /src/armada-nitro/env/sources.lock.json
RUN set -e && cd /src/armada-nitro/env \
  && python3 -c "from reconciler.modules import _circuits; _circuits.fetch()"

# Owned-shape circuits (armada-circuits @ w1-circuits-owned-shapes dev release,
# env/sources.lock.json's `armada-circuits-owned` entry): AdjudicatorSol's real
# depositFromNote/transfer/reclaim need the owned N+M+3 IC TransactOwned circuit
# (<n>x<m>_owned/{main_<n>x<m>_owned.wasm,final.zkey,vkey.json}), which has no public release
# yet, so unlike the plain shapes above it arrives as a local BuildKit additional build context
# (`circuits-owned`, build.sh) instead of an HTTPS fetch; fetch_owned() verifies every file
# against the release's own manifest.json (one sha256 per file, armada-sdk's ArtifactManifest
# format) instead of a fetched SHA256SUMS, then merges the 32 owned shape directories into the
# SAME CIRCUITS_BUILD_DIR fetch() populated above, so armada_sol.py's `_vk_value(owned=True)`
# finds `<n>x<m>_owned/vkey.json` right alongside the plain `<n>x<m>/` shapes.
COPY --from=circuits-owned . /tmp/circuits-owned/
RUN set -e && cd /src/armada-nitro/env \
  && python3 -c "from reconciler.modules import _circuits; _circuits.fetch_owned()"

# ============================ contracts ====================================
# This repository's contracts, compiled from only the Foundry inputs (remappings
# live in foundry.toml): src, script, test, lib, and env/armada-sol (the vendored Charter
# sources test/{PoolSol,HubCustodianSol,AdjudicatorSol,CharterFullStack}.t.sol import via
# foundry.toml's compilation_restrictions path and the test files' own relative imports --
# forge build compiles test/ together with src/, so it fails to resolve those imports
# without this directory, even though nothing in src/ itself depends on it). Copying only
# these (not the rest of env/) means an env/ change outside env/armada-sol never recompiles
# contracts. The output (out/, cache/) is copied into the final image.
FROM toolchain AS contracts
COPY foundry.toml foundry.lock /src/armada-nitro/
COPY src /src/armada-nitro/src
COPY script /src/armada-nitro/script
COPY test /src/armada-nitro/test
COPY lib /src/armada-nitro/lib
COPY env/armada-sol /src/armada-nitro/env/armada-sol
RUN set -e && cd /src/armada-nitro && forge build

# ============================ solc-pool =====================================
# solc 0.8.31, the compiler that env/armada-sol/provenance.json records for
# env/armada-sol/PoolSol.sol, at the svm-rs path the armada_sol reconciler module
# reads. The SHA-256 is the one binaries.soliditylang.org/linux-amd64/list.json
# gives for this build.
FROM toolchain AS solc-pool
RUN set -e \
  && mkdir -p /root/.svm/0.8.31 \
  && curl -sSfL "https://binaries.soliditylang.org/linux-amd64/solc-linux-amd64-v0.8.31+commit.fd3a2265" -o /root/.svm/0.8.31/solc-0.8.31 \
  && H=$(sha256sum /root/.svm/0.8.31/solc-0.8.31) && test "${H%% *}" = "aac9cd0116e9ae0cd3d8f64a8641381845dc9f12e2a52653de36fb619323e557" \
  && chmod +x /root/.svm/0.8.31/solc-0.8.31

# ============================ frost-signer ==================================
# Build the 2-of-3 FROST tool (tools/frost-signer) into the env image at
# /usr/local/bin/frost-signer, so the armada-frost-keygen job can run `frost-signer keygen`
# inside the deployment without a host bind mount (arn-1be). The repo's Cargo.lock is
# v4, so the stage uses rustup's current stable toolchain (bookworm's apt cargo 0.66/Rust
# 1.63 cannot parse the v4 lock file).
FROM toolchain AS frost-signer
RUN set -e \
  && apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates
RUN set -e \
  && curl -sSf https://sh.rustup.rs | sh -s -- -y
# A C linker (gcc) plus the C runtime start files (libc6-dev's crt1.o/crti.o/crtn.o)
# are required to link the Rust binary.
RUN set -e \
  && apt-get update \
  && apt-get install -y --no-install-recommends gcc libc6-dev
# rustup's rust-lld (the default linker) does not search Debian's multilib library path;
# use the system gcc as the linker instead, which finds the C libraries (libc, libm,
# libpthread, librt, libdl, crtn.o) in /usr/lib/x86_64-linux-gnu via its own search paths.
ENV RUSTFLAGS=-Clinker=gcc
COPY . /src/armada-nitro
RUN set -e && cd /src/armada-nitro \
  && /root/.cargo/bin/cargo build --release -p frost-signer \
  && cp target/release/frost-signer /usr/local/bin/frost-signer

# ============================ final image ==================================
FROM toolchain AS final

# Each upstream source tree, built in its own stage.
COPY --from=src-stablecoin-evm            /src/stablecoin-evm            /src/stablecoin-evm
COPY --from=src-evm-cctp-contracts        /src/evm-cctp-contracts        /src/evm-cctp-contracts
COPY --from=src-aave-v3-origin            /src/aave-v3-origin            /src/aave-v3-origin
COPY --from=src-lido-core                 /src/lido-core                 /src/lido-core
COPY --from=src-armada-poc                /src/armada-poc                /src/armada-poc
COPY --from=src-community-staking-module  /src/community-staking-module  /src/community-staking-module
COPY --from=src-metalex-cybercorps-contracts /src/metalex-cybercorps-contracts /src/metalex-cybercorps-contracts

# Merge the HOME caches the stages populated so jobs compile offline. These stores
# are content-addressed (solc by version, Yarn archives by hash, hardhat compilers
# by version), so overlaying one stage's copy onto the next simply unions them.
# svm-rs solc store: every forge-building stage + the contracts stage.
COPY --from=src-stablecoin-evm            /root/.svm/  /root/.svm/
COPY --from=src-evm-cctp-contracts        /root/.svm/  /root/.svm/
COPY --from=src-aave-v3-origin            /root/.svm/  /root/.svm/
COPY --from=src-lido-core                 /root/.svm/  /root/.svm/
COPY --from=src-armada-poc                /root/.svm/  /root/.svm/
COPY --from=src-community-staking-module  /root/.svm/  /root/.svm/
COPY --from=src-metalex-cybercorps-contracts /root/.svm/  /root/.svm/
COPY --from=contracts                     /root/.svm/  /root/.svm/
COPY --from=solc-pool                     /root/.svm/  /root/.svm/
# Yarn global cache: the yarn-installing stages (stablecoin-evm, lido-core, CSM).
COPY --from=src-stablecoin-evm            /root/.yarn/berry/  /root/.yarn/berry/
COPY --from=src-lido-core                 /root/.yarn/berry/  /root/.yarn/berry/
COPY --from=src-community-staking-module  /root/.yarn/berry/  /root/.yarn/berry/
# Corepack's downloaded package-manager binaries (the yarn CLI each project pins
# via its `packageManager` / .yarnrc.yml `yarnPath`). CSM pins yarn 4.1.1, which
# `just deps` re-launches from a fresh job-time clone: corepack must resolve it
# offline, so its download cache (populated when these stages ran with network)
# must be present. Content-addressed by version, so overlaying is a union.
COPY --from=src-stablecoin-evm            /root/.cache/node/corepack/  /root/.cache/node/corepack/
COPY --from=src-lido-core                 /root/.cache/node/corepack/  /root/.cache/node/corepack/
COPY --from=src-community-staking-module  /root/.cache/node/corepack/  /root/.cache/node/corepack/
# Hardhat compilers: armada-poc.
COPY --from=src-armada-poc                /root/.cache/hardhat-nodejs/  /root/.cache/hardhat-nodejs/

# System-wide git url.insteadOf so lido's step-0135 `git clone
# .../community-staking-module.git` resolves to the local copy -- no network at job time.
RUN git config --system "url.file:///src/community-staking-module.insteadOf" \
      "https://github.com/lidofinance/community-staking-module.git"

# getaddrinfo puts a public IPv6 address first on the fixturenet's IPv6 network (see the file).
COPY stack/container-build/cerc-armada-nitro-env/gai.conf /etc/gai.conf

# This repository (env/, stack/, the real env/sources.lock.json, ...), then the
# contracts build output and the circuits on top.
COPY . /src/armada-nitro
# The env image's 2-of-3 FROST tool (tools/frost-signer) at a fixed PATH location so the
# armada-frost-keygen job runs it inside the deployment (arn-1be).
COPY --from=frost-signer /usr/local/bin/frost-signer /usr/local/bin/frost-signer
COPY --from=contracts /src/armada-nitro/out   /src/armada-nitro/out
COPY --from=contracts /src/armada-nitro/cache /src/armada-nitro/cache
COPY --from=circuits  /src/armada-circuits    /src/armada-circuits

# Cheap check layer: every /src/<name> HEAD equals its pin in the real lock.
RUN bash -eu -c 'cd /src/armada-nitro \
  && while read -r name commit; do \
       have=$(git -C "/src/${name}" rev-parse HEAD); \
       [ "$have" = "$commit" ] || { echo "source ${name} at ${have}, expected ${commit}" >&2; exit 1; }; \
     done < <(jq -r ".sources[] | \"\(.name) \(.commit)\"" env/sources.lock.json)'

# Fail the build if the active Foundry version drifted from v1.8.3.
RUN forge --version | grep -q "Version: 1.8.3"
