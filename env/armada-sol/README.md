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
and the initial fee ratio, in that order.

`provenance.json` (PoolSol) and `groth16-verifier-provenance.json` (Groth16Verifier) each record:

- `monorepoCommit`, `source`, `sourceSha256`: the commit and the file that this copy comes from;
- `solc`: the compiler profile (solc 0.8.31, via IR, optimizer 200 runs, EVM version `osaka` --
  the same profile `armada-sol/scripts/emit_pool_code.py` and this repo's own `foundry.toml` use
  for these two files; "osaka", not a newer/older EVM version, is the one that reproduces
  `ArmadaSol/Bytecode/Pool/Code.lean`'s `runtimeHex` byte-for-byte);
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
from the monorepo at the new commit, and write `provenance.json` again from
`armada-sol/ArmadaSol/Bytecode/Pool/Code.lean` at that commit (`runtimeHex`, `linkPoseidonT3`,
`linkPoseidonT4`, `imm_feeAdmin`, `imm_treasury`, `imm_verifier`, `imm_maxBatch`); regenerate
`groth16-verifier-provenance.json` by compiling `Groth16Verifier.sol` under the same profile and
recording its own runtime hash (no Lean statement to cross-check it against).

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

# AdjudicatorSol

`AdjudicatorSol.sol` is the note-native Charter channel adjudicator armada-laconic-mono emits from
its Lean/Charter declaration (`armada-sol/ArmadaSol/AdjudicatorContract.lean`). The file is a copy
of `armada-sol/out/AdjudicatorSol.sol`; do not edit it here. It mirrors the custody shape of this
repository's own `src/ArmadaNitroAdjudicator.sol` (ForceMove `challenge`/`checkpoint`/`conclude`,
note deposit/transfer against the real Armada pool ABI) but authorizes participants exactly as
`NitroUtils.isAuthorizedBy` does -- an EOA signature recovers directly via `ecrecover`; a contract
participant (e.g. `HubCustodianSol`) is asked through a gas-bounded `isValidSignature(bytes32,
bytes)` staticcall (selector `0x1626ba7e`, also the EIP-1271 magic return value) -- so a
`HubCustodianSol` channel participant authorizes with its real 96-byte FROST signature, with ZERO
delegate ECDSA keys and no `ChannelAuth` stub. Every call it makes to the pool
(`transact`/`transactOwned`/`preimageOf`) goes through the real, `solc`-derived selector of the
Armada pool function it invokes -- it has no imports and declares no external library, so no
`links` entry in its provenance.

Unlike `HubCustodianSol.sol` previously, `adjudicator-sol-provenance.json` now carries a
`statement` field too: at commit `512ab7b70d`, `armada-sol/ArmadaSol/Bytecode/Adjudicator/
Code.lean` Blanc-verifies this contract bytecode-exact the same way `HubCustodian`/`Pool` are
(9047-byte runtime, Cert.lean's own certified SHA-256 `7d674f1ed453a4...be43fd`, immutable
`pool` offsets `[1834, 3738, 4169, 8321]`). `adjudicator-sol-provenance.json`'s own
`runtimeSha256` is independently reproduced here instead of copied from that Lean statement
(same reason `hub-custodian-sol-provenance.json`'s `runtimeSha256` differs from `HubCustodian`'s
own certified hash: solc's embedded metadata CBOR trailer depends on the compiled file's path
and content, not just its bytes, so a build at a different path than the monorepo's own
`armada-sol/out/AdjudicatorSol.sol` hashes differently even though every non-metadata byte,
including all four `pool` immutable slots, is identical): compiling `out/AdjudicatorSol.sol`
with the recorded solc profile (0.8.31, viaIR, 200 runs, shanghai) gives the same 9047-byte
runtime whose only non-constant bytes are the four occurrences of the `pool` immutable (offsets
recorded under `immutables.pool`); zeroing those and hashing reproduces `runtimeSha256` both from
the static compile and from an actual anvil deploy's `cast code` read-back.

The `armada_sol` reconciler module deploys it (`_deploy_charter_adjudicator`) in the same place and
under the same gate as `HubCustodianSol` (a target's `charterHubCustodianGroupKeyFile`), against
the pool `armadaSol` itself deployed and the asset list a target's `charterAdjudicatorAssets`
names; `verify()` checks `_check_runtime` plus that `pool()` and `isAsset(...)` on the live
contract match the manifest. `test/AdjudicatorSol.t.sol` is the Foundry integration suite: it
deploys the real `FROSTExternal`, Charter `HubCustodianSol` (a real 2-of-3 FROST group) and
Charter `AdjudicatorSol` together, and exercises the view getters, the dual EOA-ECDSA/FROST-EIP-1271
channel-authorized ForceMove lifecycle (`challenge`/`checkpoint`/`conclude`), and the `transfer`/
`depositFromNote` guard reverts. `test/CharterFullStack.t.sol` goes further: it deploys all three
real Charter contracts (PoolSol, Groth16Verifier, HubCustodianSol, AdjudicatorSol) together and
drives the complete note-native lifecycle -- shield, `depositFromNote`, dual EOA/FROST `conclude`,
`transfer` + unshield -- with real BN254 Groth16 proofs at every pool call.

To take a new version: copy `armada-sol/out/AdjudicatorSol.sol` from the monorepo at the new
commit, and write `adjudicator-sol-provenance.json` again the same way, re-verifying `runtimeLength`/
`immutables.pool`/`runtimeSha256` against `armada-sol/ArmadaSol/Bytecode/Adjudicator/Code.lean` at
that commit (the length and offsets, not the Lean module's own metadata-sensitive certified hash).

`test/PoolSol.t.sol` (this repository's own Foundry suite, not vendored) exercises both contracts
end to end: sealing, shielding a real ERC-20 through real circomlib Poseidon libraries, every
`checkCommon`/owner-mismatch revert path, and a real Groth16 proof (an independently-generated toy
instance, documented in the test file, since armada-circuits' own release artifacts are not
reachable from this worktree) verified through `PoolSol.transact` -> `Groth16Verifier.verify`,
including the inline unshield ERC-20 payout.
