# armada-nitro

`armada-nitro` is the Ethereum state-channel settlement layer for Armada: a go-nitro-derived ForceMove adjudicator
whose channels are funded from and settled to Armada shielded notes, with EIP-1271 contract participants so a hub's
channel participant is a custodian contract rather than an EOA.

Alongside the Solidity contracts, this repository provides a local Proof-of-Stake fixturenet — a real Geth execution
client and a real Lighthouse consensus client, both upstream releases, running every Ethereum fork through Osaka
from genesis. The fixturenet deploys the Charter-compiled contracts (`PoolSol`, `AdjudicatorSol`, `HubCustodianSol`,
`ConsensusAppSol`) next to a real local deployment of Circle's USDC (`FiatToken`) and CCTP v2, Aave v3 with a USDC
reserve and its ERC-4626 wrapper (`waUSDC`), Lido's stETH/wstETH core contracts, and MetaLeX's agreement contracts
(`CyberAgreementRegistry`, `RoundManager`, `DealManager`). A reconciler (`env/reconciler/`) brings a network to this
target state and writes a deployment manifest that the gate jobs and armada-client consume.

For a live walkthrough of the end-to-end flow, see
[the Armada client demo](https://afdudley.github.io/armada-laconic/armada-client-option2-e2e-demo.html).

## Contract behavior

**Funding from a note.** `depositFromNote(channelId, expectedHeld, [tx])` submits one Armada unshield
(`UnshieldType.NORMAL`) to the adjudicator with `adaptContract` = the adjudicator and
`adaptParams` = `depositBinding(channelId, expectedHeld)`. Both are public inputs of the proof, and the pool accepts
the transaction only from `adaptContract`, so an unshield funds exactly one channel at one holding and cannot be
submitted around the adjudicator. Anyone (a broadcaster) may submit it. The unshield amount is public (Design A).

**Payout to a note.** An allocation with `allocationType` 3 (`SHIELD`) is paid by shielding a fresh note:
`destination` is the recipient's note public key, `metadata` is `abi.encode(ShieldCiphertext)`. All `SHIELD`
allocations of one exit go into a single `pool.shield` call. Armada's shield fee is deducted from the note. Other
allocation types pay out as in go-nitro. A malformed `SHIELD` allocation (npk outside the field, bad metadata) makes
`pool.shield` revert, which blocks `transferAllAssets` for that outcome; other parties use `transfer` with their own
allocation indices.

**Contract participants.** A participant authorizes a state or challenge either as the ECDSA signer or, for a
contract, through EIP-1271 over the same EIP-191 digest. The probe is a staticcall capped at 100k gas that reads one
word, so a participant contract can only refuse its own signatures. Counterparties still rely on the custodian's
code: a custodian that stops accepting its own delegate's signatures blocks the counterparty from proving hub-signed
states. Clients should open channels only with custodians whose code hash they have verified.

**Hub custodian.** `execute(target, value, data, groupSignature)` performs one call authorized by a FROST(secp256k1,
KECCAK-256) group key over `operationHash(nonce, …)`, which binds chain id, custodian address and nonce. Delegate and
group-key administration are `onlySelf` and reached through `execute`. `revokeDelegate` takes effect after
`revocationDelay`; a counterparty holding a state signed by that delegate must register it (challenge or checkpoint)
before then, so `revocationDelay` must exceed every channel's challenge duration plus the counterparty's response
time.

**Charter `HubCustodianSol` and `AdjudicatorSol`.** The Charter build of the hub custodian authorizes every operation
with a 2-of-3 FROST threshold signature over the operation hash: `isValidSignature` verifies the group signature
against the registered group key and reports EIP-1271's valid/invalid magic value accordingly, so counterparties
verify the hub's channel states without trusting any single signer. `AdjudicatorSol` is deployed with an immutable
allow-list of assets (the fixturenet's USDC, WETH, wstETH and `waUSDC`), so `deposit` and `depositFromNote` revert
for any asset not on that list.

**Charter `Groth16Verifier` and `PoolSol`.** `Groth16Verifier` registers two families of verifying keys per
nullifier/commitment shape: a plain key for ordinary privacy-pool transactions, and a contract-owned key
(`1x1_owned`, `1x2_owned`, `2x1_owned`) for transactions whose note is bound to a contract address rather than an
EOA. The owned shapes back `AdjudicatorSol`'s own usage — `reclaim` (a single-nullifier/single-commitment owned
spend), `depositFromNote`'s merge path (two-nullifier/single-commitment, for a top-up of an already-held note), and
its split path (single-nullifier/two-commitment, for carving a held note into a payout and a remainder). `PoolSol`
exposes `ownedNullifierOf(address owner, bytes32 commitment)` so an owned note's nullifier can be recomputed and
checked against the owner's address, closing a cross-channel nullifier-reuse gap.

**Removed from go-nitro.** `setL2ToL1` and the `mirror*` functions (the L2 bridge stub): the owner-set channel map
let the owner pay out any channel's holdings under another channel's outcome.

## Provenance

| Path | Source | Pin |
|---|---|---|
| `src/nitro/` | go-nitro `packages/nitro-protocol/contracts` (MIT) | `435eb2b` (cerc-io/go-nitro v0.1.7); first vendored unmodified, changes are separate commits, including the `MultiAssetHolder.transfer` guarantee-check fix also released as cerc-io/go-nitro v0.1.8 |
| `lib/exit-format` | statechannels/exit-format (MIT) | `43450d8` (npm 0.2.0) |
| `lib/openzeppelin-contracts` | OpenZeppelin (MIT) | v4.9.3 |
| `lib/frost-secp256k1-evm` | StackOverflowExcept1on/frost-secp256k1-evm (MIT), FROST-secp256k1-KECCAK256 verifier | `65d03d0` |
| `lib/armada-poc` | ship-armada/armada-poc — pool for the tests and the local stack | `532bc064` |

## Build and test

```sh
git clone --recursive https://github.com/AFDudley/armada-nitro
forge build
forge test
```

Tests run Armada's real `PrivacyPool` with the circomlib Poseidon libraries (`lib/armada-poc/lib/poseidon_bytecode.json`)
etched at the addresses linked in `foundry.toml`; only the SNARK check is bypassed (`testingMode`).
`test/fixtures/frost-2of3.json` is a 2-of-3 threshold signature from the `frost-secp256k1-evm` crate; regenerate it
with `cargo run --manifest-path tools/frost-fixture/Cargo.toml`.

These forge tests are the inner loop, not acceptance: they run in-process with the SNARK check off.

## Fixturenet

The fixturenet lives under `stack/`, driven by `laconic-so`. Build the images, then bring up a fixturenet from a
warm base snapshot:

```sh
laconic-so --stack stack/stacks/armada-nitro-fixturenet build-containers

# Build (or rebuild) the shared base snapshot — weth, usdc, cctp, aave, lido and
# armada, plus the chain itself — once per set of pinned inputs:
stack/scripts/fixturenet-base-build <name>

# Bring up a fixturenet, restoring the base snapshot and reconciling only
# armada_nitro and funding on top of it:
stack/scripts/fixturenet-new <name>

# Tear down and reap any orphaned fixturenet state:
stack/scripts/fixturenet-teardown --reap <name>
```

`fixturenet-new` never builds the base layer itself: if no snapshot exists for the current pinned inputs, it prints
the computed cache key and exits non-zero, naming `fixturenet-base-build` as the command to run. The chain's data
directory is a capped tmpfs mount, so a fixturenet's state lives only in RAM and does not survive a host reboot.

See `docs/ENVIRONMENT.md` for the full target state, the reconciler's module list, the manifest schema, and the
gates (`armada-env-verify`, `armada-nitro-e2e`) that validate a reconciled network end to end.

### Anvil stack (contract-level inner loop)

`stack/stacks/armada-nitro` is a smaller, anvil-backed stack kept for fast contract iteration; it is not a gate.
`deploy` deploys Armada's pool (testing mode), a mock USDC, the adjudicator and a custodian; `scenario` runs a
cooperative close, then a force-close that waits out a real challenge window, then verifies chain state and the
pool's `Shield` logs:

```sh
S=$PWD/stack/stacks/armada-nitro
laconic-so --stack $S build-containers
laconic-so --stack $S deploy init --output armada-nitro-spec.yml
laconic-so --stack $S deploy create --spec-file armada-nitro-spec.yml --deployment-dir ~/deployments/armada-nitro
laconic-so deployment --dir ~/deployments/armada-nitro start
laconic-so deployment --dir ~/deployments/armada-nitro run-job armada-nitro-deploy
laconic-so deployment --dir ~/deployments/armada-nitro run-job armada-nitro-scenario
```

### Reconciler tests

```sh
cd env/reconciler && python3 -m pytest tests/test_armada_sol_charter.py
```

## Sepolia

`script/Deploy.s.sol` deploys the adjudicator, `ConsensusApp` and one custodian against an existing pool and writes
`deployments/<chainId>.json`:

```sh
ARMADA_POOL=0x5f3324b47b3CFf937BB67C30B362898E193e5216 \
HUB_GROUP_KEY_X=0x… HUB_GROUP_KEY_Y=0x… HUB_REVOCATION_DELAY=604800 \
forge script script/Deploy.s.sol --rpc-url $SEPOLIA_RPC --broadcast --private-key $KEY
```

Simulated against Sepolia `demo3`: about 8.6M gas. The group key comes from the hub's FROST DKG. Funding a channel
on Sepolia needs a real unshield proof whose `adaptContract`/`adaptParams` are set as above; the demo3 pool verifies
proofs.
