# PoolSol / Groth16Verifier

`PoolSol.sol` and `Groth16Verifier.sol` are the pool contract and its verification-key registry /
BN254 Groth16 checker, both emitted (or, for `Groth16Verifier.sol`, hand-written alongside the
emitted ones) by armada-laconic-mono's `armada-sol` package
(`armada-sol/ArmadaSol/PoolContract.lean`, through `armada-charter`'s `contract` command; see
`Groth16Verifier.sol`'s own doc comment for why it is hand-written, not generated). Both files are
copies of `armada-sol/out/PoolSol.sol` and `armada-sol/out/Groth16Verifier.sol`, because the
monorepo is private and the image clones sources anonymously. Do not edit them here.

`Groth16Verifier.sol` holds the verifying keys (`registerKey`, `registerOwnedKey`, `seal`,
`isSealed`) and checks proofs (`verify`, `verifyOwned`) through the real BN254 precompiles; PoolSol
reaches it only through plain external calls at real 4-byte selectors (`PoolSol`'s
`sealedQuery`/`verifyPlain`/`verifyOwned`) -- zero router/fallback tag dispatch, zero PayoutHelper.
PoolSol's constructor takes the fee admin, the treasury, the verifier's address, the maximum batch
and the initial fee ratio, in that order. `shield` mints shield fees as a shielded, contract-owned
note to the treasury's `npk` (never an unshielded `withdrawFees` balance -- Ruling 15/Ruling 6 of
`labbook/2026-10-18-treasury-governance-baal-safe-shielded.md` and
`labbook/2026-12-09-charter-full-dsl-and-nitro-scope.md`), and `transact`/`transactOwned` revert
`redirectUnsupported()` on `UnshieldType.redirect` (deferred alongside CCTP). `insertLeaf` requires
`!leafRecorded[leaf]` (else `duplicateCommitment()`), making commitment -> `LeafPosition` injective
by construction, and writes `leafRecorded[leaf]`/`leafPos[leaf]` after it; two views read that
mapping back -- `leafPositionOf(bytes32)` (else `unknownCommitment()`) and
`ownedNullifierOf(address owner, bytes32 commitment)` (`PoseidonT3(addressWord(owner),
leafPositionOf(commitment).startPosition)`) -- so an owned note's nullifier can be recomputed
on-chain from its commitment alone, independent of which channel holds it (the injective
per-leaf binding `AdjudicatorSol.sol`'s own `transfer`/`reclaimSettle`/`depositMerge` check every
owned spend against, closing a cross-channel nullifier-reuse gap an earlier build had).

`provenance.json` (PoolSol) and `groth16-verifier-provenance.json` (Groth16Verifier) each record:

- `monorepoCommit`, `source`, `sourceSha256`: the commit and the file that this copy comes from;
- `solc`: the compiler profile (solc 0.8.31, via IR, optimizer 200 runs, EVM version `shanghai` for
  PoolSol -- `armada-sol/ArmadaSol/Bytecode/Pool/Code.lean`'s own documented build, reproduced
  byte-for-byte by a local solc 0.8.31 compile of `out/PoolSol.sol` under this exact profile;
  `osaka` for Groth16Verifier, this repo's own `foundry.toml` default, since it is hand-written
  with no Lean statement to reproduce);
- `runtimeSha256`, `runtimeLength`: the SHA-256 of the runtime with zero bytes at the link and
  immutable offsets, and its length;
- `links`, `immutables`: those byte offsets.

PoolSol's provenance additionally records `statement`, the Lean file that holds the runtime
bytecode those numbers are about (`ArmadaSol/Bytecode/Pool/Code.lean`); Groth16Verifier.sol is
hand-written, not Lean-generated (its own doc comment: "outside this repo's Lean trust boundary"),
so it has no such statement -- its provenance is this module's own compile, taken as the record.

The `armada_sol` reconciler module (`env/reconciler/modules/armada_sol.py`) refuses a copy whose
SHA-256 differs from either `sourceSha256`. Its `verify` compares each deployed runtime with its
`runtimeSha256`.

To take a new version: copy `armada-sol/out/PoolSol.sol` and `armada-sol/out/Groth16Verifier.sol`
from the monorepo at the new commit; recompute `provenance.json`'s `runtimeSha256`/`runtimeLength`/
`links`/`immutables` the way `_compile_source()` in `env/reconciler/modules/armada_sol.py` would
(bare filename as the solc `sources` key, matching `source.name`; see that function's own doc
comment for why that differs from a path-sensitive compile of the same source) -- NOT by trusting
`ArmadaSol/Bytecode/Pool/Code.lean`'s own certified hash verbatim, the same caveat
`hub-custodian-sol-provenance.json` documents below; regenerate `groth16-verifier-provenance.json`
by compiling `Groth16Verifier.sol` the same way (no Lean statement to cross-check it against).

`env/gates/armada-sol/scenarios.ts` runs one scenario for each external function of the real,
split-verifier PoolSol on the fixturenet and prints one verdict line for each
(`stack/compose-jobs/docker-compose-armada-sol-scenario.yml`); it drives `shield(ShieldRequest[],
address)`, `merkleRoot()`, and the real `Shield`/`Transact`/`Nullified`/`Unshield`/`TransactOwned`
events against the Groth16Verifier split, not the pre-split embedded registry.

# HubCustodianSol

`HubCustodianSol.sol` is the FROST-only Charter custodian contract armada-laconic-mono emits from
its Lean/Charter declaration (`armada-sol/ArmadaSol/HubCustodianContract.lean`, via
`scripts/emit_hubcustodian_sol.py`, Blanc-verified by `ArmadaSol/Bytecode/HubCustodian/{Cert,Check,
Jumps}.lean`). The file is a copy of `armada-sol/out/HubCustodianSol.sol`; do not edit it here.
Links its own file-scoped `FROST` library externally against `src/FROSTExternal.sol` (this
repository's own code, never vendored) -- the file's own `library FROST` body (a compile-time
placeholder that always reverts) never runs on chain.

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

# ConsensusAppSol

`ConsensusAppSol.sol` is the real Charter-emitted unanimous-consensus `IForceMoveApp`
implementation (`armada-sol/ArmadaSol/ConsensusAppContract.lean`, Blanc-verified by
`ArmadaSol/Bytecode/ConsensusApp/{Cert,Check,Jumps}.lean`), bound to `ArmadaLean.Nitro.ConsensusApp`
-- the application every ledger/virtual channel in Armada's hub-and-spoke topology uses as its
`appDefinition`. Zero-arg constructor, no libraries, no immutables, `stateIsSupported` is `pure`.
`consensusapp-sol-provenance.json` records the same shape as the other Charter contracts above;
`_deploy_consensus_app()` in `env/reconciler/modules/armada_sol.py` deploys it once, in the same
`charterHubCustodianGroupKeyFile`-gated branch as the custodian/adjudicator below.

`ConsensusAppSol.sol` and `AdjudicatorSol.sol` below share one Lean-declared
`SingleAssetExit.assetMetadata` struct (`struct AssetMetadata { AssetType assetType; bytes
metadata; }`, armada-laconic-mono @ `109790cd1` unified the two contracts' previously-disagreeing
shapes onto `ArmadaSol.ConsensusApp.AssetMetadata`), so `ConsensusAppSol.stateIsSupported`'s real
compiled selector (`0x9936d812`) matches `AdjudicatorSol.checkSupported`'s hardcoded `staticcall`
target exactly: the REAL `ConsensusAppSol` serves as a genuinely working `appDefinition` for this
`AdjudicatorSol`. `test/AdjudicatorSol.t.sol`'s own
`test_challenge_checkpoint_conclude_viaRealConsensusAppSol` and `test/CharterFullStack.t.sol`'s
`test_challenge_viaRealConsensusAppSol_succeedsWhenUnanimous` exercise this live with a real
`forge test`, zero mock app; every other `challenge`/`checkpoint` test still uses a test-only
`TestConsensusApp` (declared directly against `AdjudicatorSol`'s own types, same selector, same
unanimous-consensus semantics) for lighter-weight unanimity/rejection coverage.

# AdjudicatorSol

`AdjudicatorSol.sol` is the full-Nitro-parity, note-native Charter channel adjudicator
armada-laconic-mono emits from its Lean/Charter declaration
(`armada-sol/ArmadaSol/AdjudicatorContract.lean`). The file is a copy of
`armada-sol/out/AdjudicatorSol.sol` (armada-laconic-mono @ `109790cd1`, which unified
`SingleAssetExit.assetMetadata` onto the same shared type `ConsensusAppSol.sol` uses, over
`w2-adjudicator-machine-and-statements`' `"forceMove"` challenger-digest fix);
do not edit it here. Full Nitro parity: `channelNonce`, multi-asset `SingleAssetExit[]` +
`assetIndex`, `appDefinition` + `IForceMoveApp`-shaped `stateIsSupported` staticcall,
`SignedVariablePart`/`RecoveredVariablePart.signedBy` bitmask recovery (never legacy
`whoSignedWhat`), `"forceMove"` challenger domain separation, `Guarantee`/`reclaim`,
`AllocationType.SHIELD = 3`. Authorizes participants the same way as `NitroUtils.isAuthorizedBy`
did in the superseded Opus `src/ArmadaNitroAdjudicator.sol` (now deleted): an EOA signature
recovers directly via `ecrecover`; a contract participant (e.g. `HubCustodianSol`) is asked through
a gas-bounded `isValidSignature(bytes32, bytes)` staticcall (selector `0x1626ba7e`, also the
EIP-1271 magic return value) -- so a `HubCustodianSol` channel participant authorizes with its real
96-byte FROST signature, with ZERO delegate ECDSA keys and no `ChannelAuth` stub. Every call it
makes to the pool (`transact`/`transactOwned`/`preimageOf`) goes through the real, `solc`-derived
selector of the Armada pool function it invokes. Unlike the earlier (pre-Nitro-parity) build, it
declares its own `library PoseidonT3` (`ownedNpk`'s libcall, the deposit/transfer/reclaim owned-note
derivation) -- one `links` entry, resolved against the SAME real PoseidonT3 deployment PoolSol
itself links; its only immutable is the pool address (`immutables.pool`).

`AdjudicatorSol.sol` (armada-laconic-mono @ `e7f09aa54`) fixed two bugs an earlier build had:
`depositFromNote`'s `held>0` top-up used to drop the existing holding on the floor (it spent only
the new deposit transaction, never merging it with what the channel already held); a second
`pool.transactOwned` spend, `depositMerge` (`mergeTx`, selector `0xe85da78c`'s own
`depositMergeBinding`/`depositMergeBindingOf`), now merges `[oldCommitment, depositCommitment]`
into one `mergedCommitment` (`value == held + depositVal`) when `held>0`; `depositFromNote`'s own
selector moved to `0x8c6bd34b` under its longer argument list (`mergeTx` appended). Separately,
`transfer`/`reclaimSettle` used to accept a nullifier proven for a DIFFERENT channel's holding of
the same asset; both now call `PoolSol.ownedNullifierOf(address owner, bytes32 commitment)`
(selector `0x99962f02`, PoolSol's own injective `leafPositionOf`-backed per-leaf nullifier), so
every spend check binds strictly to the specific channel's `holdings[asset][channelId]`
commitment, not just to the adjudicator's own address.

`adjudicator-sol-provenance.json`'s `solc` profile additionally sets `metadataBytecodeHash: "none"`
(`_compile_source()` in `env/reconciler/modules/armada_sol.py` reads this field and passes
`settings.metadata.bytecodeHash` through to solc): `ArmadaSol/Bytecode/Adjudicator/Code.lean`'s own
documented build turns the CBOR metadata trailer off entirely, so (unlike PoolSol/HubCustodianSol,
which leave solc's default `"ipfs"` trailer on) this contract's runtime hash never depends on the
compiled file's path -- `Cert.lean`'s own certified bytes (with the `PoseidonT3`/`pool` placeholder
bytes zeroed) reproduce `runtimeSha256`/`runtimeLength`/`links`/`immutables` here exactly, with
zero re-compile risk.

The `armada_sol` reconciler module deploys it (`_deploy_charter_adjudicator`) in the same place and
under the same gate as `HubCustodianSol`/`ConsensusAppSol` (a target's
`charterHubCustodianGroupKeyFile`), against the pool `armadaSol` itself deployed, linked against the
armada module's own real PoseidonT3, and configured with a target's `charterAdjudicatorAssets` list
(symbolic names -- `"usdc"` and the shared asset registry's `"weth"`/`"wstETH"`/`"waUSDC"` --
resolved to live addresses by `_resolve_asset()`, never literal addresses baked into target config
ahead of deploy); `verify()` checks `_check_runtime` plus that `pool()` and `isAsset(...)` on the
live contract match the manifest. `test/AdjudicatorSol.t.sol` is the Foundry integration suite: it
deploys the real `FROSTExternal`, Charter `HubCustodianSol` (a real 2-of-3 FROST group), the real
Charter `ConsensusAppSol` and a lighter-weight test-only `TestConsensusApp` (see the ConsensusAppSol
section above) as `appDefinition`, and Charter `AdjudicatorSol` together, and exercises the view
getters, the dual EOA-ECDSA/FROST-EIP-1271 channel-authorized ForceMove lifecycle
(`challenge`/`checkpoint`/`conclude`, against both the real `ConsensusAppSol` and `TestConsensusApp`
appDefinitions), and the `transfer`/`depositFromNote` guard reverts.
`test/CharterFullStack.t.sol` goes further: it deploys all four
real Charter contracts (PoolSol, Groth16Verifier, HubCustodianSol, ConsensusAppSol, AdjudicatorSol)
together and drives the note-native lifecycle -- shield (real pool), note-native deposit, dual
EOA/FROST `conclude` (real fingerprint, zero `vm.store`), `transfer` -- through an honest
`DepositTestPool` stand-in for the pool-touching steps (Ruling 6: no degenerate/toy Groth16
forging; real `transact`/`transactOwned` proof verification is exercised honestly, instead, in
`test/PoolSol.t.sol` against a real armada-circuits verifying key).

To take a new version: copy `armada-sol/out/AdjudicatorSol.sol` from the monorepo at the new
commit, and write `adjudicator-sol-provenance.json` again the same way (recompiling locally under
the recorded profile and taking that as the record, not `Code.lean`'s own certified hash verbatim,
unless `metadataBytecodeHash: "none"` is set, in which case they agree exactly).

`test/PoolSol.t.sol` (this repository's own Foundry suite, not vendored) exercises PoolSol and
Groth16Verifier end to end: sealing, shielding a real ERC-20 through real circomlib Poseidon
libraries, every `checkCommon`/owner-mismatch revert path, and -- Ruling 6: zero degenerate
`gamma2 == delta2` keys, zero toy `py_ecc` circuit instances -- a REAL armada-circuits verifying
key (`build/1x1/vkey.json`, armada-circuits @ `w1-circuits-owned-shapes`, the real `N+M+3` IC
`Transact` build) registered verbatim, proving the real BN254 `ecPairing` precompile genuinely
rejects a garbage proof. A positive (valid-witness) proof needs the real armada-circuits/armada-sdk
snarkjs proving pipeline, out of this Foundry suite's reach; per Ruling 6, Foundry tests are never
the acceptance bar for that anyway -- the live PoS fixturenet is.
