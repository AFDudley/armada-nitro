# Handoff: armada-nitro

State as of 2026-12-28 (`main` / tag `20261211-RC` @ `748931d4`; `integrated` @ `fe062711`+).

See [`docs/FEATURE_TEST_STATUS.md`](docs/FEATURE_TEST_STATUS.md) for the full commit- and line-cited audit of what is tested and working, failing/broken, and untested/deferred.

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

## Landed post-`20261211-RC` on `integrated` (`71755e3a`..`fe062711`)

- **Task 1.1 (`71755e3a`):** Vendored `DailyAggregatorSol.sol` and `RootChainSol.sol` + `src/BlobHashExternal.sol` with 5/5 Foundry E2E tests (`test/RootChainSol.t.sol`).
- **Task 1.3 (`4e5b2677`):** Vendored `SlashingArbiterSol.sol` and `BondAppSol.sol` with 5/5 Foundry E2E tests (`test/BondAppSlashing.t.sol`).
- **Task 2.1 (`24a74550`):** Vendored `NameAppSol.sol` with 5/5 Foundry E2E tests against real `AdjudicatorSol` + `HubCustodianSol` (`test/NameAppSol.t.sol`).
- **Task 2.2 + `INV-AUCTION-01` (`363bc264`, `fe062711`):** Vendored `AuthorityAuctionSol.sol` (including domain-separated `delegateSubAuthority` hijack fix) with 4/4 Foundry E2E tests (`test/AuthorityAuctionSol.t.sol`). Total Foundry suite: 90/90 passing.

## Next steps

1. Wire the 6 post-RC Charter contracts (`DailyAggregatorSol`, `RootChainSol`, `SlashingArbiterSol`, `BondAppSol`, `NameAppSol`, `AuthorityAuctionSol`) into `env/reconciler/modules/armada_sol.py` (including `runtimeLength`/`runtimeSha256`/`links` provenance) and extend `env/gates/` to cover cumulative voucher settlement, real EIP-4844 `RootChain` anchoring, `BondApp` equivocation slashing through `AdjudicatorSol`, `NameApp` checkpointing, and `AuthorityAuction` on the live PoS fixturenet.
2. Delete or port the remaining pre-Charter legacy compose jobs, Anvil stack entrypoint, and verification scripts documented in [`docs/FEATURE_TEST_STATUS.md`](docs/FEATURE_TEST_STATUS.md), and fix `check_golden_regeneration.py` (`hostRpcUrl` drift) and `cerc-armada-nitro-env/build.sh` (`ARMADA_CIRCUITS_OWNED_DIR` default).
3. Keep BN254 `Groth16Verifier.sol` strictly labeled dev/testnet only until `PQ-2` swaps in the post-quantum STARK verifier (`armada-laconic/labbook/2026-12-11-pq-curve-advisory-and-seam-plan.md`).
