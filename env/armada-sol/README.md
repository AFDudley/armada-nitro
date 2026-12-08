# PoolSol

`PoolSol.sol` is the pool contract that armada-laconic-mono emits from its Lean declaration
(`armada-sol/ArmadaSol/PoolContract.lean`, through `armada-charter`'s `contract` command). The file
is a copy of `armada-sol/out/PoolSol.sol`, because the monorepo is private and the image clones
sources anonymously. Do not edit it here.

`provenance.json` records:

- `monorepoCommit`, `source`, `sourceSha256`: the commit and the file that this copy comes from;
- `solc`: the compiler profile (the image's `solc-pool` stage supplies solc 0.8.31);
- `statement`, `runtimeSha256`, `runtimeLength`: the Lean file that holds the runtime bytecode the
  bytecode statements are about, and the SHA-256 of that runtime with zero bytes at the link and
  immutable offsets;
- `links`, `immutables`: those byte offsets.

The `armada_sol` reconciler module (`env/reconciler/modules/armada_sol.py`) refuses a copy whose
SHA-256 differs from `sourceSha256`. Its `verify` compares the deployed runtime with
`runtimeSha256`.

To take a new version: copy `armada-sol/out/PoolSol.sol` from the monorepo at the new commit, and
write `provenance.json` again from `armada-sol/ArmadaSol/Bytecode/Pool/Code.lean` at that commit
(`runtimeHex`, `linkPoseidonT3`, `linkPoseidonT4`, `imm_feeAdmin`, `imm_treasury`, `imm_maxBatch`).

`env/gates/armada-sol/scenarios.ts` runs one scenario for each external function of PoolSol on the fixturenet and
prints one verdict line for each (`stack/compose-jobs/docker-compose-armada-sol-scenario.yml`).

# HubCustodianSol

`HubCustodianSol.sol` is the FROST-only Charter custodian contract armada-laconic-mono emits from
its Lean/Charter declaration (`armada-sol/ArmadaSol/HubCustodianContract.lean`, via
`scripts/emit_hubcustodian_sol.py`, Blanc-verified by `ArmadaSol/Bytecode/HubCustodian/{Cert,Check,
Jumps}.lean`). The file is a copy of `armada-sol/out/HubCustodianSol.sol`; do not edit it here.
Unlike `HubCustodian.sol` (this repository's own contract, which inlines
frost-secp256k1-evm/FROST.sol), it links its own file-scoped `FROST` library externally against
`src/FROSTExternal.sol` -- the file's own `library FROST` body (a compile-time placeholder that
always reverts) never runs on chain.

`hub-custodian-sol-provenance.json` records the same shape as `provenance.json` above
(`monorepoCommit`, `source`, `sourceSha256`, `solc`, `statement`, `runtimeSha256`, `runtimeLength`,
`links`), with one difference worth noting: `runtimeSha256` is the SHA-256 of the runtime
produced by `_compile_source()`'s unlinked-compile-then-patch path (what the real deploy and
`_check_runtime` both use) with the `FROST` link bytes zeroed -- NOT the SHA-256 the Lean
`Code.lean` module comment states for `Cert.lean`'s own certified bytes, which were compiled with
the FROST address baked into `settings.libraries` directly. solc's metadata hash covers
`settings.libraries`, so those two compiles differ in their metadata trailer even with the same
link bytes zeroed (`Code.lean`'s own comment: "A deployment against a real FROST address must be
re-compiled and re-lifted, not patched"). Vendoring this file re-verified both independently:
compiling `out/HubCustodianSol.sol` with `settings.libraries` baking in the placeholder
`0x1111...11` reproduces `Cert.lean`'s certified bytes byte-for-byte (SHA-256
`0fdf6373a77231dbd6acfe34dcb22d04d304e3ad37b32e82d29438465792fbcb`, the Lean statement's own
proof target); compiling it unlinked and patching (any address, then zeroing) gives
`hub-custodian-sol-provenance.json`'s own `runtimeSha256`.

The `armada_sol` reconciler module deploys it (`_deploy_charter_hub_custodian`) once a target sets
`charterHubCustodianGroupKeyFile`, linking against a freshly deployed `FROSTExternal`
(`src/FROSTExternal.sol`, this repository's own code, never vendored). `test/HubCustodianSol.t.sol`
is the Foundry integration suite: it links the same source against the real `FROSTExternal`
(`foundry.toml`'s `libraries` pin plus `deployCodeTo` etching the real bytecode there) and
exercises `execute`, ETH forwarding, `rotateGroupKey`, and EIP-1271 `isValidSignature` with real
FROST signatures (single-signer, via `test/helpers/FrostOffchainSigner.sol`'s cross-pragma bridge,
and a genuine 2-of-3 threshold aggregate from the `tools/frost-fixture` Rust crate).

To take a new version: copy `armada-sol/out/HubCustodianSol.sol` from the monorepo at the new
commit, and write `hub-custodian-sol-provenance.json` again the same way, re-verifying against
`armada-sol/ArmadaSol/Bytecode/HubCustodian/Code.lean` at that commit.

