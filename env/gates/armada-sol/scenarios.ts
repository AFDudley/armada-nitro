// ABOUTME: One scenario per external function of PoolSol (env/armada-sol/PoolSol.sol) on the
// ABOUTME: fixturenet, each checked on chain, with one verdict line per function.

/**
 * PoolSol scenarios (armada-laconic `labbook/2026-11-24-pool-for-nitro.md` §7, items P1, P2;
 * Wave 3 Charter cutover). The manifest's `armadaSol` entry (env/reconciler/modules/armada_sol.py)
 * names BOTH the real, vendored `PoolSol.sol` (armada-sol @ e4d663dcf6, env/armada-sol/
 * provenance.json) and its split verification-key registry/BN254 checker, the real vendored
 * `Groth16Verifier.sol` (`manifest.armadaSol.groth16Verifier`, env/armada-sol/groth16-verifier-
 * provenance.json) -- PoolSol reaches it only through plain external calls at real 4-byte
 * selectors (`isSealed`, `verify`, `verifyOwned`), zero router/fallback tag dispatch, zero
 * `PayoutHelper`. The constructor sets the initial fee ratio and the empty-tree root (P1), so
 * `shield` needs no prior `setFeeRatio` call; it DOES need the verifier already sealed, which
 * `armada_sol.py`'s own `apply()` does as part of the deploy this script runs after.
 *
 * `poolInterface()` declares the REAL ABI both contracts are vendored with: `shield(ShieldRequest[],
 * address)` (IArmadaPool.shield's exact selector, src/armada/IArmadaPool.sol, independently
 * confirmed against `forge inspect env/armada-sol/PoolSol.sol:PoolSol methods` while writing this
 * revision: `cd6a3d7f`) and the real `Shield`/`Transact`/`Nullified`/`Unshield`/`TransactOwned`
 * events Armada's own pool modules already emit (lib/armada-poc/contracts/privacy-pool/
 * interfaces/{IShieldModule,ITransactModule}.sol), also independently confirmed topic-for-topic
 * against `forge inspect ... events`. `FEE_RATIO_SLOT = 23` is PoolSol's OWN storage slot for its
 * `feeRatio` struct -- unaffected by the Groth16Verifier split (verification keys and the sealed
 * flag moved OUT of PoolSol entirely, onto the separate verifier contract; nothing before
 * `feeRatio` in PoolSol's own declaration order changed) -- independently re-verified against
 * `forge inspect env/armada-sol/PoolSol.sol:PoolSol storageLayout` while writing this revision,
 * not a stale holdover from the pre-split layout.
 *
 * The scenarios run in this order:
 *
 *   0. Groth16Verifier.isSealed(): the manifest's `groth16Verifier` address must read `true` --
 *      the real gate `shield`/`transact`/`transactOwned` all reach through a plain `staticcall`
 *      to this exact function (PoolSol's `sealedQuery`), never a storage read on PoolSol itself.
 *   1. setFeeRatio(1, 200) from the fee admin: the `FeeRatioSet` event, and storage slot 23
 *      (`feeRatio`, solc's layout) holds the two halves.
 *   2. shield three notes of 10 USDC each in one batched `shield(ShieldRequest[], address)` call:
 *      the payer's balance drops by 30 USDC, the pool's rises by 30 USDC, and the one `Shield`
 *      event PER note (lib/armada-poc's ShieldModule emits one `Shield` log per shielded note,
 *      not one batched log for the whole call -- its own `commitments` field is always a single-
 *      element array; independently confirmed by decoding a real receipt) gives `commitments[0]`
 *      (the plaintext preimage: npk, token, value after the shield fee), which hashes with
 *      Poseidon(npk, token, value) to the leaf each independent depth-16 tree (circomlibjs,
 *      Railgun's zero value, P2) expects. Step 1 set a nonzero fee ratio, so PoolSol's own
 *      `shield` (Ruling 15: shield fees must be shielded) ALSO emits a second `Shield` event per
 *      note for a contract-owned fee-note credited to the treasury's npk, its own leaf inserted
 *      right after the note's own leaf -- the independent tree below interleaves a fee leaf after
 *      every main leaf to match. After the batch, `pool.merkleRoot()` (a real view call) must
 *      equal that independently computed root.
 *   3. transactOwned: a real N+M+3-IC Groth16 proof from @armada/sdk's TransactOwned witness/
 *      prove pipeline (`proveOwnedTransaction`, `@armada/sdk/internal`), spending a note this
 *      script mints itself with a deliberately owner-derived npk (`npk = Poseidon(ownerField,
 *      random)`, TransactOwned.circom §1a) through the same real `shield` call scenario 2 uses
 *      -- PoolSol's own `transactOwned` (selector 4b5d810b) checks `ownerField == msg.sender`
 *      directly, no wallet/signature involved, so the payer account both mints and spends the
 *      note. Shape 1x1_owned is the only owned shape this fixturenet's Groth16Verifier registers
 *      (armada_sol.py's `_OWNED_TESTING_ARTIFACT_CONFIGS`), matching AdjudicatorSol's own
 *      single-nullifier/single-commitment depositFromNote/transfer/reclaim usage -- the call is
 *      expected to succeed (no revert).
 *   4. transact: a real plain (non-owned) Groth16 proof of a private transfer, built end-to-end
 *      by @armada/sdk (`createArmadaSdk`, `wallet.sync()`/`planTransfer()`/`proveAll()`) against
 *      PoolSol's own deployed address: the SDK's own sync independently rebuilds the local tree
 *      from PoolSol's `Shield`/`Transact`/`TransactOwned` logs and verifies it against
 *      `pool.merkleRoot()` on every sync (throwing `RootMismatchError` on divergence), so a sync
 *      that resolves is already proof the proof's root is PoolSol's own. `ownerField`/
 *      `publicOutputs` (the Charter 9-field BoundParams' P2a additions) come back zero/empty
 *      from @armada/sdk's own plain-transact witness builder, so this proof only ever satisfies
 *      `transact` (407ae1b2), never `transactOwned` -- the call is expected to succeed (no
 *      revert).
 *
 * Each verdict line is `VERDICT <function> PASS|FAIL <detail>`. The script exits non-zero when any
 * verdict is FAIL.
 *
 * Run via `npx hardhat run --network hub` from /src/armada-poc, copied to scripts/gates/ there
 * first (stack/compose-jobs/docker-compose-armada-sol-scenario.yml).
 */

import { ethers } from "hardhat";
import * as fs from "fs";
import { buildPoseidon } from "circomlibjs";
// @armada/sdk is vendored as a local-only `npm pack` tarball at image-build time (Dockerfile's
// src-armada-poc stage, env/sources.lock.json's `armada-sdk` entry) -- not published anywhere.
// Its /node, /prover, /internal subpaths resolve correctly only under a package.json-`exports`-
// aware module resolution strategy; this project's tsconfig.json uses the classic ("Node")
// strategy, which ignores `exports` and cannot find their types. The `armada-sol-scenario` job
// (stack/compose-jobs/docker-compose-armada-sol-scenario.yml) sets
// `TS_NODE_COMPILER_OPTIONS='{"module":"node16","moduleResolution":"node16"}'` to fix resolution
// for this one run without editing armada-poc's own vendored tsconfig.json.

import {
  createArmadaSdk,
  deriveKeyset,
  buildShieldRequest,
  generateShieldPrivateKey,
  buildTransactOwnedCalldata,
  MemoryStorageAdapter,
} from "@armada/sdk";
import { FilesystemArtifactSource } from "@armada/sdk/node";
import { createSnarkjsProver } from "@armada/sdk/prover";
import { buildOwnedWitness } from "@armada/sdk/internal";

const MANIFEST_PATH = process.env.MANIFEST_PATH || "/env/manifest.json";
const SOURCE_PATH =
  process.env.POOLSOL_SOURCE || "/src/armada-nitro/env/armada-sol/PoolSol.sol";
const CIRCUITS_BUILD_DIR =
  process.env.CIRCUITS_BUILD_DIR || "/src/armada-circuits/build";
const SHIELD_AMOUNT = ethers.parseUnits("10", 6);
const TRANSFER_AMOUNT = ethers.parseUnits("3", 6);
const FEE_NUM = 1n;
const FEE_DEN = 200n;
const FEE_RATIO_SLOT = 23n;
// PoolSol's OWN storage slot for `treasuryFees` (solc's layout; `forge inspect
// env/armada-sol/PoolSol.sol:PoolSol storageLayout`) -- a `mapping(address => uint256)`, so
// the fee note's `feesBefore` for scenario 2 below (Ruling 15: shield fees must be shielded)
// is read as `keccak256(abi.encode(token, TREASURY_FEES_SLOT))`.
const TREASURY_FEES_SLOT = 22n;
const TREE_DEPTH = 16;
const SHIELD_NOTE_COUNT = 3;
// ERC20 in Railgun/Armada's TokenType enum (src/armada/IArmadaPool.sol).
const TOKEN_TYPE_ERC20 = 0;
// Railgun's zero value (armada-laconic labbook/2026-11-24-pool-for-nitro.md §2.1).
const ZERO_VALUE = BigInt(
  "0x0488f89b25bc7011eaf6a5edce71aeafb9fe706faa3c0a5cd9cbe868ae3b9ffc",
);

// PoolSol's Transaction (out/PoolSol.sol); Railgun's is the same without the last two fields of
// BoundParams (ownerField, publicOutputs).
const PREIMAGE = "(bytes32,(uint8,address,uint256),uint120)";
const CIPHERTEXT = "(bytes32[4],bytes32,bytes32,bytes,bytes)";
const PROOF = "((uint256,uint256),(uint256[2],uint256[2]),(uint256,uint256))";
const POOL_TXN = `(${PROOF},bytes32,bytes32[],bytes32[],(uint16,uint72,uint8,uint64,address,bytes32,${CIPHERTEXT}[],bytes32,${PREIMAGE}[]),${PREIMAGE})`;

// IArmadaPool's ShieldRequest (src/armada/IArmadaPool.sol): the preimage PREIMAGE already names,
// paired with a ShieldCiphertext (bytes32[3] encryptedBundle, bytes32 shieldKey) -- unvalidated
// on-chain (lib/armada-poc ShieldModule.sol's `_validateCommitmentPreimage` never reads it), so
// scenario 2 below sends zeroed ciphertext rather than a real ECIES-encrypted one.
const SHIELD_CIPHERTEXT = "(bytes32[3],bytes32)";
const SHIELD_REQUEST = `(${PREIMAGE},${SHIELD_CIPHERTEXT})`;

type Verdict = { fn: string; pass: boolean; detail: string };

// Printed immediately (not buffered to the end): the real-proof section below (scenarios 3/4)
// drives @armada/sdk's own sync/proving pipeline against the live chain, which can throw before
// every verdict is recorded (a RootMismatchError, a missing artifact, an RPC hiccup) -- buffering
// every verdict to one final loop would silently lose 0/1/2's real on-chain results whenever 3/4
// throws first.
const verdicts: Verdict[] = [];
function recordVerdict(v: Verdict): void {
  verdicts.push(v);
  console.log(`VERDICT ${v.fn} ${v.pass ? "PASS" : "FAIL"} ${v.detail}`);
}

function poolInterface(source: string): ethers.Interface {
  const errors = [...source.matchAll(/^\s*error (\w+)\(\);/gm)].map(
    (m) => `error ${m[1]}()`,
  );
  return new ethers.Interface([
    // IArmadaPool.shield (src/armada/IArmadaPool.sol), selector cd6a3d7f: Charter's PoolSol
    // matches Armada's own pool so both can be driven through the same adjudicator/SDK code.
    `function shield(${SHIELD_REQUEST}[] shieldRequests, address integrator)`,
    "function setFeeRatio(uint128 num, uint128 den)",
    `function transact(${POOL_TXN}[] batch)`,
    `function transactOwned(${POOL_TXN}[] batch)`,
    "function merkleRoot() view returns (bytes32)",
    "function treeNumber() view returns (uint256)",
    "function nextLeafIndex() view returns (uint256)",
    // lib/armada-poc/contracts/privacy-pool/interfaces/{IShieldModule,ITransactModule}.sol --
    // the exact events Charter's PoolSol is vendored to emit in place of today's `Shielded`.
    `event Shield(uint256 treeNumber, uint256 startPosition, ${PREIMAGE}[] commitments, ${SHIELD_CIPHERTEXT}[] shieldCiphertext, uint256[] fees)`,
    `event Transact(uint256 treeNumber, uint256 startPosition, bytes32[] hash, ${CIPHERTEXT}[] ciphertext)`,
    "event Nullified(uint16 treeNumber, bytes32[] nullifier)",
    "event Unshield(address to, (uint8,address,uint256) token, uint256 amount, uint256 fee)",
    "event TransactOwned(uint256 treeNumber, uint256 startPosition, bytes32[] hash)",
    "event FeeRatioSet(uint128 num, uint128 den)",
    ...errors,
  ]);
}

/** circomlibjs ships no type declarations; this names the two members `treeRoot` calls. */
interface PoseidonHasher {
  (inputs: bigint[]): unknown;
  F: { toString: (value: unknown) => string };
}

/**
 * The root of a depth-16 incremental Merkle tree over `leaves`, in insertion order, with Poseidon
 * as the hash and Railgun's zero value padding every missing sibling (armada-laconic labbook
 * 2026-11-24-pool-for-nitro.md §2.1, §7 item P2). Independent of the pool's own `insertLeaf`.
 */
function treeRoot(poseidon: PoseidonHasher, leaves: bigint[]): bigint {
  const hash2 = (a: bigint, b: bigint): bigint =>
    BigInt(poseidon.F.toString(poseidon([a, b])));
  const zeros = [ZERO_VALUE];
  for (let level = 0; level < TREE_DEPTH; level++)
    zeros.push(hash2(zeros[level], zeros[level]));
  let level = leaves;
  for (let depth = 0; depth < TREE_DEPTH; depth++) {
    const next: bigint[] = [];
    for (let i = 0; i < level.length; i += 2)
      next.push(
        hash2(level[i], i + 1 < level.length ? level[i + 1] : zeros[depth]),
      );
    level = next.length > 0 ? next : [zeros[depth + 1]];
  }
  return level[0];
}

/**
 * The sibling path (bottom-up) for `leaves[index]` in the SAME depth-16 incremental Merkle tree
 * `treeRoot` computes above -- one sibling hash per level, Railgun's zero value padding any
 * missing sibling. Feeds @armada/sdk's `BuildOwnedWitnessParams.inputs[].merkleProofElements`
 * (TransactOwned.circom's own path-element witness input) for the owned-note spend below.
 */
function merklePath(
  poseidon: PoseidonHasher,
  leaves: bigint[],
  index: number,
): bigint[] {
  const hash2 = (a: bigint, b: bigint): bigint =>
    BigInt(poseidon.F.toString(poseidon([a, b])));
  const zeros = [ZERO_VALUE];
  for (let level = 0; level < TREE_DEPTH; level++)
    zeros.push(hash2(zeros[level], zeros[level]));
  let level = leaves;
  let pos = index;
  const path: bigint[] = [];
  for (let depth = 0; depth < TREE_DEPTH; depth++) {
    const isRight = pos % 2 === 1;
    const siblingIndex = isRight ? pos - 1 : pos + 1;
    path.push(siblingIndex < level.length ? level[siblingIndex] : zeros[depth]);
    const next: bigint[] = [];
    for (let i = 0; i < level.length; i += 2)
      next.push(
        hash2(level[i], i + 1 < level.length ? level[i + 1] : zeros[depth]),
      );
    level = next.length > 0 ? next : [zeros[depth + 1]];
    pos = Math.floor(pos / 2);
  }
  return path;
}

/** PoolSol's `shield` ABI (built from the raw source by `poolInterface()`) has unnamed tuple
 * components, so ethers refuses a named object for a struct argument ("cannot use object value
 * with unnamed components"); @armada/sdk's `buildShieldRequest()` returns exactly that named-
 * object shape (`ShieldRequest`: `{preimage: {npk, token: {...}, value}, ciphertext:
 * {...}}`), built for a typed contract wrapper, not for a raw-ABI call like this one. Converts
 * it to the same positional-array shape scenario 2 above builds by hand (PREIMAGE/
 * SHIELD_CIPHERTEXT). */
function toPositionalShieldRequest(shieldRequest: {
  preimage: {
    npk: string;
    token: {
      tokenType: number | bigint;
      tokenAddress: string;
      tokenSubID: number | bigint;
    };
    value: number | bigint;
  };
  ciphertext: { encryptedBundle: [string, string, string]; shieldKey: string };
}): unknown[] {
  const { preimage, ciphertext } = shieldRequest;
  return [
    [
      preimage.npk,
      [
        preimage.token.tokenType,
        preimage.token.tokenAddress,
        preimage.token.tokenSubID,
      ],
      preimage.value,
    ],
    [ciphertext.encryptedBundle, ciphertext.shieldKey],
  ];
}

/**
 * Every leaf PoolSol's real tree currently holds, in position order, reconstructed
 * independently of the pool's own `insertLeaf` -- across ALL THREE leaf-inserting event types
 * (`Shield`, `Transact`, `TransactOwned`), not just `Shield`: once any real `transact`/
 * `transactOwned` call has landed (e.g. a prior run of this job against the same persisted
 * deployment), its own output commitments are ALSO leaves, and a reconstruction that only
 * scans `Shield` silently undercounts from that point on. `Shield`'s own `commitments` are
 * plaintext preimages (independently Poseidon-hashed here, same formula `hashPreimage` uses);
 * `Transact`/`TransactOwned` emit the already-computed commitment hash directly (`hash`), so
 * those are used verbatim. Each event's `startPosition` places its commitments at the exact
 * leaf index rather than relying on block/log-index ordering.
 */
async function scanAllLeaves(
  pool: ethers.Contract,
  iface: ethers.Interface,
  poseidon: PoseidonHasher,
  deployBlock: number,
): Promise<bigint[]> {
  const total = Number(await pool.nextLeafIndex());
  const leaves: (bigint | undefined)[] = new Array(total);

  const shieldLogs = await pool.queryFilter(
    pool.filters.Shield(),
    deployBlock,
    "latest",
  );
  for (const log of shieldLogs) {
    const parsed = iface.parseLog(log);
    const start = Number(parsed!.args.startPosition);
    (parsed!.args.commitments as ethers.Result[]).forEach((c, i) => {
      leaves[start + i] = BigInt(
        poseidon.F.toString(poseidon([BigInt(c[0]), BigInt(c[1][1]), c[2]])),
      );
    });
  }
  for (const filter of [
    pool.filters.Transact(),
    pool.filters.TransactOwned(),
  ]) {
    const logs = await pool.queryFilter(filter, deployBlock, "latest");
    for (const log of logs) {
      const parsed = iface.parseLog(log);
      const start = Number(parsed!.args.startPosition);
      (parsed!.args.hash as string[]).forEach((h, i) => {
        leaves[start + i] = BigInt(h);
      });
    }
  }

  if (leaves.some((l) => l === undefined))
    throw new Error(
      `scanAllLeaves: gap in the reconstructed ${total}-leaf tree (a leaf-inserting event this script doesn't scan?)`,
    );
  return leaves as bigint[];
}

async function main() {
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf-8"));
  const poolSol: string = manifest.armadaSol.pool;
  const groth16Verifier: string = manifest.armadaSol.groth16Verifier;
  const usdcAddress: string = manifest.armada.usdc;
  const iface = poolInterface(fs.readFileSync(SOURCE_PATH, "utf-8"));
  for (const [fn, selector] of [
    ["shield", "0xcd6a3d7f"],
    ["transact", "0x407ae1b2"],
    ["transactOwned", "0x4b5d810b"],
  ]) {
    if (iface.getFunction(fn)!.selector !== selector)
      throw new Error(
        `${fn} selector ${iface.getFunction(fn)!.selector}, expected ${selector}`,
      );
  }
  const signers = await ethers.getSigners();
  const byAddress = (a: string) => {
    const s = signers.find((x) => x.address.toLowerCase() === a.toLowerCase());
    if (!s) throw new Error(`${a} is not among the hub network's signers`);
    return s;
  };
  const feeAdmin = byAddress(manifest.armadaSol.feeAdmin);
  const payer = byAddress(manifest.testAccounts[0].address);
  const pool = new ethers.Contract(poolSol, iface, ethers.provider);
  const usdc = await ethers.getContractAt("MockUSDCV2", usdcAddress);
  const poseidon = await buildPoseidon();

  // 0. Groth16Verifier.isSealed(): the real split-verifier gate shield/transact/transactOwned
  // all reach through a plain staticcall, never a storage read on PoolSol itself (module
  // comment). A direct `isSealed()` call is the independent oracle this scenario checks.
  {
    const verifierIface = new ethers.Interface([
      "function isSealed() view returns (bool)",
    ]);
    const verifier = new ethers.Contract(
      groth16Verifier,
      verifierIface,
      ethers.provider,
    );
    const sealed: boolean = await verifier.isSealed();
    recordVerdict({
      fn: "isSealed",
      pass: sealed,
      detail: `Groth16Verifier ${groth16Verifier} isSealed() = ${sealed}`,
    });
  }

  // 1. setFeeRatio
  {
    const receipt = await (
      await pool.connect(feeAdmin).getFunction("setFeeRatio")(FEE_NUM, FEE_DEN)
    ).wait();
    const events = receipt!.logs
      .map((l: ethers.Log) => iface.parseLog(l))
      .filter((e) => e?.name === "FeeRatioSet");
    const slot = BigInt(
      await ethers.provider.getStorage(poolSol, FEE_RATIO_SLOT),
    );
    const stored = { num: slot & ((1n << 128n) - 1n), den: slot >> 128n };
    const pass =
      events.length === 1 &&
      events[0]!.args.num === FEE_NUM &&
      events[0]!.args.den === FEE_DEN &&
      stored.num === FEE_NUM &&
      stored.den === FEE_DEN;
    recordVerdict({
      fn: "setFeeRatio",
      pass,
      detail: `tx ${receipt!.hash}; FeeRatioSet events ${events.length}; slot 23 = ${stored.num}/${stored.den}`,
    });
  }

  // 2. shield three notes in one batched `shield(ShieldRequest[], address)` call, checking the
  // resulting Merkle root (IArmadaPool.shield / IShieldModule.Shield, see the module comment).
  // Step 1 above already set a nonzero fee ratio, so PoolSol's own `shield` (Ruling 15: shield
  // fees must be shielded, env/armada-sol/README.md's PoolSol section) emits a SECOND `Shield`
  // event per note whenever that note's fee is nonzero: a contract-owned fee-note credited to
  // the treasury's npk, inserted as its own leaf immediately after the note's own leaf, before
  // the next request's own leaf -- the expected leaf list and event count below interleave a fee
  // leaf after every main leaf this way, matching PoolSol.shield's own per-request insertion
  // order exactly (confirmed against its own `if (0 < fee) { ... insertLeaf(feeCommitment) ...
  // }` block, inside the same per-request loop iteration as the main leaf).
  {
    const npks = Array.from({ length: SHIELD_NOTE_COUNT }, () =>
      BigInt(ethers.hexlify(ethers.randomBytes(31))),
    );
    const fee = (SHIELD_AMOUNT * FEE_NUM) / FEE_DEN;
    const treasury = BigInt(manifest.armadaSol.treasury);
    // `treasuryFees[usdc]` BEFORE this call (0 on a never-shielded-before pool, but read live so
    // this verdict stays correct on a re-run against an already-deployed pool too): PoolSol's own
    // `feeNpk = Poseidon(treasury, feesBefore)` derivation means each of this batch's 3 fee notes
    // (same per-note fee, but a different cumulative `feesBefore` each) gets a genuinely
    // different npk/commitment, exactly like the 3 main notes' own random npks do.
    const treasuryFeesBefore = BigInt(
      await ethers.provider.getStorage(
        poolSol,
        ethers.keccak256(
          ethers.AbiCoder.defaultAbiCoder().encode(
            ["address", "uint256"],
            [usdcAddress, TREASURY_FEES_SLOT],
          ),
        ),
      ),
    );
    // Leaves already in PoolSol's tree from any PRIOR shield/transact/transactOwned (a previous
    // run of this job against the same persisted deployment, or armada_sol.py's own idempotent
    // apply(), never redeploys once `monorepoCommit` matches): the independent tree below must
    // start from those, not just this batch's own leaves, or its root can never match PoolSol's
    // real (cumulative, ever-growing) one.
    const priorLeaves: bigint[] = await scanAllLeaves(
      pool,
      iface,
      poseidon,
      manifest.armadaSol.deployBlock ?? 0,
    );
    const expectedLeaves: bigint[] = [...priorLeaves];
    npks.forEach((npk, i) => {
      expectedLeaves.push(
        BigInt(
          poseidon.F.toString(
            poseidon([npk, BigInt(usdcAddress), SHIELD_AMOUNT - fee]),
          ),
        ),
      );
      if (fee > 0n) {
        const feesBeforeThis = treasuryFeesBefore + BigInt(i) * fee;
        const feeNpk = BigInt(
          poseidon.F.toString(poseidon([treasury, feesBeforeThis])),
        );
        expectedLeaves.push(
          BigInt(
            poseidon.F.toString(poseidon([feeNpk, BigInt(usdcAddress), fee])),
          ),
        );
      }
    });
    const expectedEventCount =
      fee > 0n ? SHIELD_NOTE_COUNT * 2 : SHIELD_NOTE_COUNT;
    const shieldRequests = npks.map((npk) => [
      [
        ethers.toBeHex(npk, 32),
        [TOKEN_TYPE_ERC20, usdcAddress, 0n],
        SHIELD_AMOUNT,
      ],
      [[ethers.ZeroHash, ethers.ZeroHash, ethers.ZeroHash], ethers.ZeroHash],
    ]);

    const payerBefore: bigint = await usdc.balanceOf(payer.address);
    const poolBefore: bigint = await usdc.balanceOf(poolSol);
    await (
      await usdc
        .connect(payer)
        .approve(poolSol, SHIELD_AMOUNT * BigInt(SHIELD_NOTE_COUNT))
    ).wait();
    const receipt = await (
      await pool.connect(payer).getFunction("shield")(
        shieldRequests,
        ethers.ZeroAddress,
      )
    ).wait();
    const events = receipt!.logs
      .filter(
        (l: ethers.Log) => l.address.toLowerCase() === poolSol.toLowerCase(),
      )
      .map((l: ethers.Log) => iface.parseLog(l))
      .filter((e) => e?.name === "Shield");
    const payerDelta = payerBefore - (await usdc.balanceOf(payer.address));
    const poolDelta = (await usdc.balanceOf(poolSol)) - poolBefore;
    const commitments: bigint[] =
      events.length === expectedEventCount
        ? events
            .flatMap((e) => e!.args.commitments as ethers.Result[])
            .map((c: ethers.Result) =>
              BigInt(
                // c is PREIMAGE's positional shape (npk, token, value); c[1] is TokenData
                // (tokenType, tokenAddress, tokenSubID), PREIMAGE/CIPHERTEXT being unnamed
                // tuples throughout this file (same positional access the batch-decoding below
                // uses).
                poseidon.F.toString(
                  poseidon([BigInt(c[0]), BigInt(c[1][1]), c[2]]),
                ),
              ),
            )
        : [];
    const thisBatchLeaves = expectedLeaves.slice(priorLeaves.length);
    const eventsOk =
      events.length === expectedEventCount &&
      events.every((e) => e!.args.commitments.length === 1) &&
      commitments.length === thisBatchLeaves.length &&
      commitments.every((c, i) => c === thisBatchLeaves[i]) &&
      payerDelta === SHIELD_AMOUNT * BigInt(SHIELD_NOTE_COUNT) &&
      poolDelta === SHIELD_AMOUNT * BigInt(SHIELD_NOTE_COUNT);

    const onChainRoot = BigInt(await pool.merkleRoot());
    const computedRoot = treeRoot(poseidon, expectedLeaves);
    const rootsOk = onChainRoot === computedRoot;

    recordVerdict({
      fn: "shield",
      pass: eventsOk && rootsOk,
      detail:
        `tx ${receipt!.hash}; ${SHIELD_NOTE_COUNT} notes, ${expectedEventCount} Shield events ` +
        `(fee=${fee} per note); payer -${payerDelta}; pool +${poolDelta}; ` +
        `merkleRoot() ${ethers.toBeHex(onChainRoot, 32)} ` +
        `(independent depth-16 root ${ethers.toBeHex(computedRoot, 32)})`,
    });
  }

  // 3. transactOwned: a real N+M+3 owned Groth16 proof (@armada/sdk's TransactOwned witness/
  // prove pipeline) spending a note this script mints itself with a deliberately owner-derived
  // npk (`npk = Poseidon(ownerField, random)`, TransactOwned.circom §1a) through the same real
  // `shield` call scenario 2 uses -- PoolSol's own `transactOwned` checks `ownerField ==
  // msg.sender` directly (ITransactModule.sol), no wallet/signature involved, so the payer
  // account both mints and spends the note. Shape 1x1_owned is the ONLY owned shape this
  // fixturenet's Groth16Verifier registers (armada_sol.py's `_OWNED_TESTING_ARTIFACT_CONFIGS`).
  {
    const ownerField = ethers.zeroPadValue(payer.address, 32);
    const ownerFieldBig = BigInt(ownerField);
    const random = ethers.hexlify(ethers.randomBytes(16)).slice(2);
    const npk = BigInt(
      poseidon.F.toString(poseidon([ownerFieldBig, BigInt(`0x${random}`)])),
    );
    const requestedValue = ethers.parseUnits("5", 6);

    const position = (
      await scanAllLeaves(
        pool,
        iface,
        poseidon,
        manifest.armadaSol.deployBlock ?? 0,
      )
    ).length;

    await (await usdc.connect(payer).approve(poolSol, requestedValue)).wait();
    await (
      await pool.connect(payer).getFunction("shield")(
        [
          [
            [
              ethers.toBeHex(npk, 32),
              [TOKEN_TYPE_ERC20, usdcAddress, 0n],
              requestedValue,
            ],
            [
              [ethers.ZeroHash, ethers.ZeroHash, ethers.ZeroHash],
              ethers.ZeroHash,
            ],
          ],
        ],
        ethers.ZeroAddress,
      )
    ).wait();

    const leaves = await scanAllLeaves(
      pool,
      iface,
      poseidon,
      manifest.armadaSol.deployBlock ?? 0,
    );
    const onChainRootAfterShield = BigInt(await pool.merkleRoot());
    const computedRootAfterShield = treeRoot(poseidon, leaves);
    if (onChainRootAfterShield !== computedRootAfterShield)
      throw new Error(
        `independent root after owned-note shield ${ethers.toBeHex(computedRootAfterShield, 32)} ` +
          `!= on-chain ${ethers.toBeHex(onChainRootAfterShield, 32)}`,
      );

    const fee = (requestedValue * FEE_NUM) / FEE_DEN;
    const noteValue = requestedValue - fee;
    const encryptionIdentity = await deriveKeyset(ethers.randomBytes(32));
    const ownedManifest = JSON.parse(
      fs.readFileSync(`${CIRCUITS_BUILD_DIR}/manifest.json`, "utf-8"),
    );

    const witnessParams = {
      inputs: [
        {
          random,
          value: noteValue,
          position,
          merkleProofElements: merklePath(poseidon, leaves, position),
        },
      ],
      outputs: [
        {
          receiverAddress: encryptionIdentity.shieldedAddress,
          value: noteValue,
        },
      ],
      tokenAddress: usdcAddress,
      sender: {
        masterPublicKey: encryptionIdentity.masterPublicKey,
        viewingPublicKey: encryptionIdentity.viewingPublicKey,
        viewingPrivateKey: encryptionIdentity.viewingPrivateKey,
        nullifyingKey: encryptionIdentity.nullifyingKey,
        spendingPublicKey: encryptionIdentity.spendingPublicKey,
        senderAddress: encryptionIdentity.shieldedAddress,
      },
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: noteValue,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot: onChainRootAfterShield,
      treeNumber: Number(await pool.treeNumber()),
      chainType: 0,
      chainId: 31337,
      ownerField,
    };

    const ownedArtifacts = new FilesystemArtifactSource(CIRCUITS_BUILD_DIR, {
      manifest: ownedManifest,
    });
    const ownedProver = createSnarkjsProver();
    let detail: string;
    let pass: boolean;
    try {
      const built = await buildOwnedWitness(witnessParams);
      const artifactSet = await ownedArtifacts.resolve(built.shape);
      const proof = await ownedProver.prove(built.formattedInputs, artifactSet);
      const {
        merkleRoot,
        boundParamsHash,
        nullifiers,
        commitmentsOut,
        ownerField: ownerFieldOut,
      } = built.publicInputs;
      const publicSignals = [
        merkleRoot,
        boundParamsHash,
        ...nullifiers,
        ...commitmentsOut,
        ownerFieldOut,
      ];
      const verified = await ownedProver.verify(
        proof,
        publicSignals,
        artifactSet.vkey,
      );
      if (!verified)
        throw new Error(
          "owned proof failed self-verification against the real vkey",
        );

      // transactOwned's recordOwnedOutputs (PoolSol.sol) requires EVERY output commitment to
      // carry its plaintext CommitmentPreimage in boundParams.publicOutputs -- an owned spend's
      // outputs are never ciphertext-only like a plain transact's. @armada/sdk's own output
      // builder still goes through the normal encrypted-note path (it places no ownership
      // requirement on outputs, by design), so this reads the output npk/value it already
      // computed back out of the witness and republishes them as that required preimage.
      const publicOutputs = [
        {
          npk: built.formattedInputs.npkOut[0]!,
          tokenType: TOKEN_TYPE_ERC20,
          tokenAddress: usdcAddress,
          tokenSubID: 0n,
          value: built.formattedInputs.valueOut[0]!,
        },
      ];
      const txData = {
        proof,
        merkleRoot: built.publicInputs.merkleRoot,
        nullifiers: built.publicInputs.nullifiers,
        commitments: built.publicInputs.commitmentsOut,
        boundParams: { ...built.boundParams, publicOutputs },
      };
      const calldata = buildTransactOwnedCalldata([txData], poolSol);
      const receipt = await (
        await payer.sendTransaction({
          to: calldata.to,
          data: calldata.data,
          value: calldata.value,
        })
      ).wait();
      pass = receipt!.status === 1;
      detail =
        `tx ${receipt!.hash}; real 1x1_owned Groth16 proof, ownerField ${ownerField}, ` +
        `note value ${noteValue} (requested ${requestedValue}, fee ${fee})`;
    } finally {
      await ownedProver.close();
    }
    recordVerdict({ fn: "transactOwned", pass, detail });
  }

  // 4. transact: a real plain (non-owned) Groth16 proof of a private transfer, built end-to-end
  // by @armada/sdk against PoolSol's own deployed address (see the module comment).
  {
    const config = {
      pool: {
        chainId: 31337,
        poolAddress: poolSol,
        deployBlock: manifest.armadaSol.deployBlock ?? 0,
        usdcAddress,
      },
      rpc: { urls: [process.env.HUB_RPC || "http://127.0.0.1:8545"] },
      storage: new MemoryStorageAdapter(),
      prover: createSnarkjsProver(),
      // FilesystemArtifactSource expects the FLAT packaged-release layout
      // (<shape>/main_<shape>.wasm); the baked-in plain-shape release (v0.1.0-dev,
      // env/sources.lock.json's `armada-circuits` entry) still has circom's raw compiler
      // output layout (<shape>/main_<shape>_js/main_<shape>.wasm) -- a tiny inline
      // ArtifactSource reads that nested path directly instead.
      artifacts: {
        async resolve(shape: { nullifiers: number; commitments: number }) {
          const key = `${shape.nullifiers}x${shape.commitments}`;
          const dir = `${CIRCUITS_BUILD_DIR}/${key}`;
          const wasm = fs.readFileSync(
            `${dir}/main_${key}_js/main_${key}.wasm`,
          );
          const zkey = fs.readFileSync(`${dir}/final.zkey`);
          const vkeyRaw = fs.readFileSync(`${dir}/vkey.json`);
          const vkey = JSON.parse(vkeyRaw.toString("utf-8"));
          return { wasm, zkey, vkey, vkeyRaw };
        },
      },
    };
    const sdk = await createArmadaSdk(config);
    let detail: string;
    let pass: boolean;
    try {
      const walletA = await sdk.wallet.fromRootSecret(ethers.randomBytes(32), {
        creationBlock: manifest.armadaSol.deployBlock ?? 0,
      });
      const walletB = await sdk.wallet.fromRootSecret(ethers.randomBytes(32), {
        creationBlock: manifest.armadaSol.deployBlock ?? 0,
      });

      const { shieldRequest } = await buildShieldRequest(
        {
          shieldedAddress: walletA.shieldedAddress,
          amount: SHIELD_AMOUNT,
          tokenAddress: usdcAddress,
        },
        generateShieldPrivateKey(),
      );
      await (await usdc.connect(payer).approve(poolSol, SHIELD_AMOUNT)).wait();
      await (
        await pool.connect(payer).getFunction("shield")(
          [toPositionalShieldRequest(shieldRequest)],
          ethers.ZeroAddress,
        )
      ).wait();

      await walletA.sync();
      const plans = await walletA.planTransfer({
        outputs: [{ to0zk: walletB.shieldedAddress, amount: TRANSFER_AMOUNT }],
      });
      const handles = await walletA.proveAll(plans);
      const txData = handles[0]!.toTransactionData();
      const calldata = handles[0]!.toTransactCalldata();

      const receipt = await (
        await payer.sendTransaction({
          to: calldata.to,
          data: calldata.data,
          value: calldata.value,
        })
      ).wait();
      pass = receipt!.status === 1;
      const shape = `${txData.nullifiers.length}x${txData.commitments.length}`;
      detail = `tx ${receipt!.hash}; real ${shape} proof, root ${await pool.merkleRoot()}`;
    } finally {
      await sdk.close();
    }
    recordVerdict({ fn: "transact", pass, detail });
  }

  return verdicts.every((v) => v.pass) ? 0 : 1;
}

// hardhat run's own process can otherwise hang on an open RPC/WS handle; exit explicitly (as
// pool-e2e.ts does).
main()
  .then((code) => process.exit(code))
  .catch((e) => {
    console.error(e);
    process.exit(2);
  });
