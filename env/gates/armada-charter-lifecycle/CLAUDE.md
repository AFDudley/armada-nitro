# env/gates/armada-charter-lifecycle/

The channel-authorization lifecycle of Charter's `HubCustodianSol.sol`, `AdjudicatorSol.sol`,
and `ConsensusAppSol.sol` (env/armada-sol/), on the fixturenet.

- `scenarios.ts` (hardhat, ethers 6) — real 2-of-3 FROST threshold execute() on the custodian,
  then a `[aliceEOA, hubCustodianSol]` channel's `challenge` -> `checkpoint` -> `conclude`
  against the real `ConsensusAppSol` as `appDefinition`. Alice's real secp256k1 ECDSA signature
  recovers through `ecrecover`; the hub's real FROST signature is checked live through
  `HubCustodianSol.isValidSignature` -> `FROSTExternal.verifySignature` -> the EIP-1271 magic
  value. The channel's outcome is empty (no asset moves) -- `depositFromNote`'s real path needs
  a plain `transact` Groth16 proof whose output npk is forced to `AdjudicatorSol.ownedNpk`,
  which `@armada/sdk`'s plain-transact witness builder has no public API to do (an honest,
  separately reported gap). Prints one line `VERDICT <name> PASS|FAIL <detail>` for
  `hubCustodianExecute`, `challenge`, `checkpoint`, `conclude`, and exits non-zero on any FAIL.
  Imports `../adjudicator-abi` (the one shared, forge-artifact-backed AdjudicatorSol ABI loader
  every gate that calls into it uses) and loads `HubCustodianSol`'s ABI from the same
  `/src/armada-nitro/out` forge build output, never hand-written.

The `armada-charter-lifecycle` job (`stack/compose-jobs/docker-compose-armada-charter-lifecycle-
scenario.yml`) copies `scenarios.ts` and `../adjudicator-abi.ts` into
`/src/armada-poc/scripts/gates/` and runs it there, under armada-poc's own hardhat project
(node_modules, hardhat.config.ts, `--network hub`) -- the same project
`armada-sol-scenario`'s job uses, but this script needs none of `@armada/sdk`'s subpath
exports, so it runs with ts-node's plain defaults. The custodian/adjudicator/consensus-app
addresses and the FROST group key come from the manifest's `charterHubCustodian`/
`charterConsensusApp`/`charterAdjudicatorSol` entries, which the `armada_sol` reconciler module
(`env/reconciler/modules/armada_sol.py`) writes; the FROST key shares come from the
`armada-frost-keygen` job's own `/env/share-1`, `/env/share-2`, `/env/share-3`.
