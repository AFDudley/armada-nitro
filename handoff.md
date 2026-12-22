# Handoff: armada-nitro

State as of 2026-12-22 (`integrated` / `main` @ `748931d4`, tagged `20261211-RC`).

Design and scope references:
- `docs/ENVIRONMENT.md` (real PoS Geth + Lighthouse fixturenet target state: USDC, Aave v3 + `StataToken` `waUSDC`, Lido, Armada pool, Nitro)
- `armada-laconic/labbook/2026-12-09-charter-full-dsl-and-nitro-scope.md` (full Charter mandatory; virtual channels + `ConsensusApp` mandatory; shielded fee notes; `redirect` & CCTP deferred; live PoS Geth + Lighthouse sole acceptance bar)
- `armada-laconic/labbook/2026-12-11-pq-curve-advisory-and-seam-plan.md` (BN254 `Groth16Verifier.sol` strictly dev/testnet only; PQ STARK verifier swap `PQ-2` behind `PoolSol`'s `immutable verifier` seam)
- `armada-laconic-mono/docs/laconic-nitro-hub-equanimity-plan.md` (Nitro Hub L2 -> Laconic -> Equanimity coordination plan)

## Landed at `20261211-RC` (`integrated` @ `748931d4`)

- **Atomic Charter cutover complete:** Legacy Opus Solidity (`ArmadaNitroAdjudicator.sol`, `HubCustodian.sol`, `PoolSpend.sol`, `CommitmentHoldings.sol`, `reconciler.modules.armada_nitro`, delegate-ECDSA scripts) is deleted. `src/` contains only `FROSTExternal.sol`, `armada/IArmadaPool.sol`, and `nitro/interfaces/{IForceMoveApp,INitroTypes}.sol`.
- **Vendored Charter contracts (`env/armada-sol/`):** `AdjudicatorSol.sol`, `PoolSol.sol`, `HubCustodianSol.sol`, `ConsensusAppSol.sol`, and `Groth16Verifier.sol` (BN254 dev/testnet only) with SHA-256 provenance manifests matching `armada-laconic-mono@20261211-RC` (including `depositFromNote` `held > 0` `2x1_owned` merge + `PoolSol.ownedNullifierOf` cross-channel nullifier binding + `1x2_owned` dual-asset exits + unified `AssetMetadata` selector `0x9936d812`).
- **Real Groth16 proofs & live PoS acceptance:** 20/20 live PoS Geth + Lighthouse + Aave v3 `waUSDC` + 2-of-3 FROST `HubCustodianSol.execute` + real `armada-circuits` 32-shape `TransactOwned` proofs (`depositFromNote` top-up, `wrongNullifier` discrimination, `reclaim`, `transfer` `SHIELD`) pass end-to-end with clean teardown.

## Host Docker status (`kelce`)

- Docker runs on `/var/lib/docker-overlay2` (2 TiB thin XFS ZVOL `kelce-qvos/DATA/docker-zvol`, `overlay2`, ~9 s startup). Warm PoS base snapshot cached under `~/deployments/.snapshots/`.

## Next steps

1. Vendor and wire the new Charter contracts from `armada-laconic-mono/armada-sol/` into `env/armada-sol/` and the PoS reconciler/gates per `armada-laconic-mono/docs/laconic-nitro-hub-equanimity-plan.md`:
   - **Task 1:** L1 `RootChain` + daily aggregator (`ML1`/`MC1`), `BondApp` + EIP-1271 slashing arbiter (`AR3`/`T0-4`/`T0-5`).
   - **Task 2:** `NameApp` (`IForceMoveApp`) and `AuthorityAuction`.
2. Extend `env/gates/` to cover cumulative voucher settlement, `RootChain` anchoring, `BondApp` equivocation slashing, and `NameApp` checkpointing on the live PoS fixturenet.
3. Keep BN254 `Groth16Verifier.sol` strictly labeled dev/testnet only until `PQ-2` swaps in the post-quantum STARK verifier (`armada-laconic/labbook/2026-12-11-pq-curve-advisory-and-seam-plan.md`).
