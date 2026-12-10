# env/gates/armada-charter-lifecycle/

The FULL Ruling-6 live PoS acceptance chain (armada-laconic
`labbook/2026-12-09-charter-full-dsl-and-nitro-scope.md` Ruling 6) over Charter's
`HubCustodianSol.sol`, `AdjudicatorSol.sol`, `ConsensusAppSol.sol`, `PoolSol.sol` (env/armada-sol/),
on the fixturenet.

- `scenarios.ts` (hardhat, ethers 6, `@armada/sdk`) — real cryptography end to end, never Anvil,
  never a degenerate key:
  - `hubCustodianExecute` — a real 2-of-3 FROST threshold signature authorizes
    `HubCustodianSol.execute`, round-tripping `rotateGroupKey` (`onlySelf`).
  - `shield` — Alice shields two USDC notes into PoolSol (one per `depositFromNote` call below).
  - `hubWrapAndShield` — the hub (four real FROST `execute()` calls: USDC approve, real Aave v3
    `StataToken.deposit`, waUSDC approve, `PoolSol.shield`) wraps USDC into real `waUSDC` and
    shields it.
  - `depositFromNote` / `depositFromNoteTopUp` — `AdjudicatorSol.depositFromNote`, each a real
    plain `transact()` Groth16 proof whose SOLE output is `@armada/sdk@2bd39a47`'s
    `ContractOwnedOutputRequest(owner: AdjudicatorSol, random, value)`, bound via
    `encodeDepositBinding(channelId, expectedHeld)`. The first funds the ledger channel from
    `held=0`. The second (`held>0` top-up) ALSO sends a SECOND, real `2x1_owned` `transactOwned()`
    Groth16 proof (`depositMerge`, `AdjudicatorSol.sol`'s `depositMergeBinding`, selector
    `0xe85da78c`) merging the existing held note with the fresh deposit note into one new held
    note — the fix (armada-laconic-mono @ `6a5ccb55f`) for the held>0 drop an earlier revision of
    this script documented and exercised as a real, structural bug (`depositFromNote` computed
    `amount = held + depositNote.value` and then required `preimageOf(newCommitment).value ==
    amount`, but `preimageOf(newCommitment)` IS `depositNote` by PoolSol's own hash-binding,
    making the check unsatisfiable whenever `held != 0`). The deposit's own plain `transact()`
    proof mints `depositCommitment`, which `PoolSol.transact` records into `rootHistory`
    immediately, inside the SAME top-level `depositFromNote` call; `depositMerge`'s own
    `2x1_owned` proof is computed against that exact post-deposit root and spends
    `[oldCommitment, depositCommitment]`, strictly bound via `pool.ownedNullifierOf(adjudicator,
    <commitment>)` (an injective per-leaf nullifier, `PoolSol`'s own `leafRecorded`/`leafPos`
    duplicate-commitment check) and `depositMergeBinding(channelId, oldCommitment,
    depositCommitment)`. Also proves, via a live `staticCall`, that a mergeTx with its two
    nullifiers swapped (each now bound to the OTHER note, not its own) reverts `wrongNullifier`.
  - `challenge` / `checkpoint` / `conclude` — the funded `[aliceEOA, hubCustodianSol]` LEDGER
    channel, concluding on a real outcome (two zero-amount placeholder `SIMPLE` allocations plus
    an `AllocationType.GUARANTEE` allocation naming a second, virtual channel).
  - `virtualChallenge` / `virtualCheckpoint` / `virtualConclude` — a second `[aliceEOA,
    hubCustodianSol]` channel (different `channelNonce`), concluding on an outcome of two
    `AllocationType.SHIELD` allocations (Alice's real settlement destination, plus a zero-amount
    placeholder) summing to the ledger channel's guaranteed amount.
  - `reclaim` — `AdjudicatorSol.reclaim`, a real `transactOwned()` (1x1_owned) Groth16 proof
    spending the ledger channel's full held collateral note into a new held note for the virtual
    channel (`AllocationType.GUARANTEE` + `GuaranteeMetadata{left,right}`).
  - `transfer` — `AdjudicatorSol.transfer`, a real `transactOwned()` (1x1_owned) Groth16 proof
    spending the virtual channel's held note into a single `AllocationType.SHIELD` payout note
    (the other allocation is the zero-amount placeholder, consuming no output slot).
  - `scanSettlementNote` / `unshield` — Alice reads `PoolSol.preimageOf` to confirm her settlement
    note's on-chain disclosure (a real check, not just local math), then unshields it with a real
    PLAIN `transact()` Groth16 proof. Her settlement note's npk is
    `ownedNpk(<Alice's real masterPublicKey as a 32-byte field element>, random)` —
    `@armada/sdk`'s `ownedNpk`/`ContractOwnedOutputRequest` is deliberately generic over its
    "owner" field element (`TransactNote`'s own `npk = Poseidon(masterPublicKey, random)` is the
    SAME formula with the owner specialized to a real wallet key), so reusing it here mints a note
    that is both publicly disclosed (satisfying `transactOwned`'s "every output disclosed"
    requirement — `transactOwned()` itself can never unshield, so a plain `transact()` is the only
    path out) and spendable later by a real EdDSA-signed plain `transact()`, with no SDK changes
    needed.

  Prints one line `VERDICT <name> PASS|FAIL <detail>` per scenario, and exits non-zero on any
  FAIL.
  Imports `./adjudicator-abi` (the shared, forge-artifact-backed AdjudicatorSol ABI loader every
  gate that calls into it uses) and `./pool-tree` (the shared PoolSol ABI/depth-16 Poseidon tree
  helpers `env/gates/armada-sol/scenarios.ts` also uses), both copied alongside this file at job
  run time (see below). Loads `HubCustodianSol`'s ABI from the same `/src/armada-nitro/out` forge
  build output, never hand-written.

The `armada-charter-lifecycle` job (`stack/compose-jobs/docker-compose-armada-charter-lifecycle-
scenario.yml`) copies `scenarios.ts`, `../adjudicator-abi.ts`, and `../pool-tree.ts` into
`/src/armada-poc/scripts/gates/` and runs it there, under armada-poc's own hardhat project
(node_modules, hardhat.config.ts, `--network hub`) — this gate now drives `@armada/sdk`'s
`/node`, `/prover`, `/internal` subpaths (shield, depositFromNote, reclaim, transfer, unshield),
so the job sets the same `TS_NODE_COMPILER_OPTIONS`/`DISABLE_V8_COMPILE_CACHE` overrides
`armada-sol-scenario`'s job does. The custodian/adjudicator/consensus-app/pool addresses and the
FROST group key come from the manifest's `charterHubCustodian`/`charterConsensusApp`/
`charterAdjudicatorSol`/`armadaSol` entries, which the `armada_sol` reconciler module
(`env/reconciler/modules/armada_sol.py`) writes; `assets.waUSDC` comes from the `aave` module
(`env/reconciler/modules/aave.py`); the FROST key shares come from the `armada-frost-keygen` job's
own `/env/share-1`, `/env/share-2`, `/env/share-3`. The job also runs `--only funding` first (the
scenario shields and transfers real USDC, so test accounts are topped up like
`armada-sol-scenario`'s job does).
