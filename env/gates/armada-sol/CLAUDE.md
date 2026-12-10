# env/gates/armada-sol/

The scenarios of PoolSol, the pool contract that armada-laconic-mono emits from Lean
(env/armada-sol/README.md), on the fixturenet.

- `scenarios.ts` (hardhat, ethers 6, `@armada/sdk`) — one scenario for each external function of
  PoolSol: `setFeeRatio`, `shield`, `transact`, `transactOwned`. Each result is checked on chain:
  events, storage by solc's layout, and USDC balances. The `transact`/`transactOwned` scenarios
  use a real Groth16 proof built end-to-end by `@armada/sdk` (plain and owned N+M+3-IC shapes
  respectively) against PoolSol itself, both expected to PASS. Prints one line
  `VERDICT <function> PASS|FAIL <detail>` for each function, and exits non-zero when one is FAIL.
  Its PoolSol ABI/depth-16 Poseidon tree helpers (`poolInterface`, `treeRoot`, `merklePath`,
  `scanAllLeaves`, `toPositionalShieldRequest`) live in the shared `../pool-tree.ts` (imported
  here as `./pool-tree` once copied into the job's own flat `scripts/gates/` directory — see
  below), not duplicated locally; `env/gates/armada-charter-lifecycle/scenarios.ts` imports the
  SAME module for its own shield/depositFromNote/reclaim/transfer steps, so the tree math can
  never drift between the two gates.

The `armada-sol-scenario` job (`stack/compose-jobs/docker-compose-armada-sol-scenario.yml`) copies
`scenarios.ts` AND `../pool-tree.ts` into `/src/armada-poc/scripts/gates/` and runs it there, under
armada-poc's own hardhat project (node_modules, hardhat.config.ts, `--network hub`) --
`@armada/sdk` itself is vendored into that same `node_modules/@armada/sdk` at image-build time
(Dockerfile's `src-armada-poc` stage, env/sources.lock.json's `armada-sdk` entry), not imported by
relative path. The pool comes from the manifest's `armadaSol` entry, which the `armada_sol`
reconciler module (`env/reconciler/modules/armada_sol.py`) writes.
