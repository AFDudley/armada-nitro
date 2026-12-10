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
 *   3. transact: a real Groth16 proof of a private transfer, made by Armada's SDK, shielded into
 *      and scanned directly from PoolSol itself (not a separate Armada pool): the engine loads
 *      PoolSol as its network (`engine.loadNetwork(chain, poolSol, ...)`, called directly rather
 *      than through armada-poc's loadNetworkIntoEngine wrapper -- see the call site comment),
 *      shields the transfer's input note into PoolSol through the same real `shield` call
 *      scenario 2 uses,
 *      and the SDK's own scan picks up PoolSol's `Shield`/`Nullified`/`Transact` logs to build a
 *      proof whose Merkle root is PoolSol's own current root. The SDK encodes Railgun's
 *      `transact` (selector d8ae136a); this script adds `ownerField = 0` and
 *      `publicOutputs = []` to make PoolSol's `transact` (407ae1b2), which PoolSol then verifies
 *      through `Groth16Verifier.verify` (never an in-pool registry). Both pools hash only the
 *      seven core bound parameters into the proof, so the proof stays valid, and -- because the
 *      root now really is PoolSol's -- the call is expected to succeed (no revert).
 *   4. transactOwned: the same transaction under selector 4b5d810b. Its `ownerField` is zero, not
 *      the caller, so the expected revert is `ownerMismatch` -- checked before PoolSol ever
 *      reaches `Groth16Verifier.verifyOwned`. The circuit release has no owned circuit either way
 *      (armada_sol.py's own `apply()` registers no `registerOwnedKey` shape), so the verdict is
 *      FAIL regardless.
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

import {
  initializeEngine,
  clearDatabase,
  getEngine,
  shutdownEngine,
} from "../../lib/sdk/init";
import { createWallet, DEFAULT_ENCRYPTION_KEY } from "../../lib/sdk/wallet";
import { initializeProver } from "../../lib/sdk/prover";
import {
  createShieldRequest,
  generateShieldPrivateKey,
} from "../../lib/sdk/shield";
import {
  createProvider,
  createPollingProvider,
  scanWalletBalances,
} from "../../lib/sdk/network";
import {
  createPrivateTransfer,
  getSpendableBalance,
} from "../../lib/sdk/transfer";
import { getChainById, getRpcUrl } from "../../lib/sdk/chain-config";

import {
  POI,
  POINodeInterface,
  RailgunWallet,
  TXIDVersion,
} from "@railgun-community/engine";
import { ChainType, Chain } from "@railgun-community/shared-models";

// Same stub as env/gates/pool-e2e/pool-e2e.ts -- POI is not part of this environment.
class StubPOINodeInterface extends POINodeInterface {
  isActive(): boolean {
    return false;
  }
  async isRequired(): Promise<boolean> {
    return false;
  }
  async getPOIsPerList() {
    return {};
  }
  async getPOIMerkleProofs() {
    return [];
  }
  async validatePOIMerkleroots(): Promise<boolean> {
    return true;
  }
  async submitPOI(): Promise<void> {
    /* no-op */
  }
  async submitLegacyTransactProofs(): Promise<void> {
    /* no-op */
  }
}
POI.init([], new StubPOINodeInterface());

const MANIFEST_PATH = process.env.MANIFEST_PATH || "/env/manifest.json";
const SOURCE_PATH =
  process.env.POOLSOL_SOURCE || "/src/armada-nitro/env/armada-sol/PoolSol.sol";
const SCAN_TIMEOUT_MS = 60_000;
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
const RAILGUN_TXN = `(${PROOF},bytes32,bytes32[],bytes32[],(uint16,uint72,uint8,uint64,address,bytes32,${CIPHERTEXT}[]),${PREIMAGE})`;

// IArmadaPool's ShieldRequest (src/armada/IArmadaPool.sol): the preimage PREIMAGE already names,
// paired with a ShieldCiphertext (bytes32[3] encryptedBundle, bytes32 shieldKey) -- unvalidated
// on-chain (lib/armada-poc ShieldModule.sol's `_validateCommitmentPreimage` never reads it), so
// scenario 2 below sends zeroed ciphertext rather than a real ECIES-encrypted one.
const SHIELD_CIPHERTEXT = "(bytes32[3],bytes32)";
const SHIELD_REQUEST = `(${PREIMAGE},${SHIELD_CIPHERTEXT})`;

type Verdict = { fn: string; pass: boolean; detail: string };

// Printed immediately (not buffered to the end): the real-proof section below (scenarios 3/4)
// drives @railgun-community/engine's full merkle-sync machinery, which some Charter PoolSol
// deployments cannot get through (see the call site comment) -- buffering every verdict to one
// final loop would silently lose 0/1/2's real on-chain results whenever 3/4 throws first.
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

/** The custom error a call reverts with, or "none" when it does not revert. */
async function revertName(
  iface: ethers.Interface,
  from: ethers.Signer,
  to: string,
  data: string,
): Promise<string> {
  try {
    await from.call({ to, data });
    return "none";
  } catch (e: unknown) {
    const err = e as { data?: string; info?: { error?: { data?: string } } };
    const revertData = err.data ?? err.info?.error?.data;
    if (!revertData) throw e;
    const parsed = iface.parseError(revertData);
    return parsed ? parsed.name : `unknown(${revertData})`;
  }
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

async function waitForBalance(
  walletId: string,
  chain: Chain,
  wallet: RailgunWallet,
  tokenAddress: string,
  minAmount: bigint,
): Promise<void> {
  const start = Date.now();
  while (Date.now() - start < SCAN_TIMEOUT_MS) {
    await scanWalletBalances(walletId, chain);
    if ((await getSpendableBalance(wallet, chain, tokenAddress)) >= minAmount)
      return;
    await new Promise((r) => setTimeout(r, 3000));
  }
  throw new Error(
    `spendable balance didn't reach ${minAmount} within ${SCAN_TIMEOUT_MS / 1000}s`,
  );
}

/** PoolSol's `shield` ABI (built from the raw source by `poolInterface()`) has unnamed tuple
 * components, so ethers refuses a named object for a struct argument ("cannot use object value
 * with unnamed components"); armada-poc's `createShieldRequest()` returns exactly that named-
 * object shape (`ShieldRequestStruct`: `{preimage: {npk, token: {...}, value}, ciphertext:
 * {...}}`), built for the real Railgun SDK's own typed contract wrapper, not for a raw-ABI call
 * like this one. Converts it to the same positional-array shape scenario 2 above builds by hand
 * (PREIMAGE/SHIELD_CIPHERTEXT). */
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
    const poseidon = await buildPoseidon();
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
    // Leaves already in PoolSol's tree from any PRIOR shield (a previous run of this job
    // against the same persisted deployment, or armada_sol.py's own idempotent apply(), never
    // redeploys once `monorepoCommit` matches): the independent tree below must start from
    // those, not just this batch's own leaves, or its root can never match PoolSol's real
    // (cumulative, ever-growing) one.
    const priorLogs = await pool.queryFilter(
      pool.filters.Shield(),
      manifest.armadaSol.deployBlock ?? 0,
      "latest",
    );
    const priorLeaves: bigint[] = priorLogs.flatMap((log) => {
      const parsed = iface.parseLog(log);
      return (parsed!.args.commitments as ethers.Result[]).map(
        (c: ethers.Result) =>
          BigInt(
            poseidon.F.toString(
              poseidon([BigInt(c[0]), BigInt(c[1][1]), c[2]]),
            ),
          ),
      );
    });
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

  // 3 and 4. a real proof from Armada's SDK, shielded into and scanned directly from PoolSol
  // itself (see the module comment). Charter's split-verifier PoolSol (env/armada-sol/PoolSol.sol)
  // declares no shieldFee()/unshieldFee() view functions -- Railgun's fee registry moved out of
  // the pool entirely in the split (module comment, "zero router/fallback tag dispatch, zero
  // PayoutHelper"); armada-poc's loadNetworkIntoEngine wrapper (lib/sdk/network.ts) always reads
  // both via RailgunVersionedSmartContracts.fees() after loading the network, purely to log them
  // -- this scenario never reads loadNetworkIntoEngine's own return value -- so against PoolSol
  // that unconditional read reverts (no data, selector 0x01c37790) before the engine ever gets to
  // scan a single block. engine.loadNetwork itself (the real network registration + merkle sync
  // this scenario actually needs) is called directly here instead of through that wrapper.
  clearDatabase();
  await initializeEngine("armadasol");
  const chain: Chain = getChainById(31337) ?? {
    type: ChainType.EVM,
    id: 31337,
  };
  {
    const deploymentBlock = manifest.armadaSol.deployBlock ?? 0;
    const fallbackProvider = createProvider(getRpcUrl(chain), chain.id);
    const pollingProvider = await createPollingProvider(
      fallbackProvider,
      chain.id,
    );
    await getEngine().loadNetwork(
      chain,
      poolSol,
      ethers.ZeroAddress,
      ethers.ZeroAddress,
      ethers.ZeroAddress,
      ethers.ZeroAddress,
      fallbackProvider,
      pollingProvider,
      {
        [TXIDVersion.V2_PoseidonMerkle]: deploymentBlock,
        [TXIDVersion.V3_PoseidonMerkle]: deploymentBlock,
      },
      undefined,
      false,
    );
  }
  await initializeProver();
  const walletA = await createWallet(DEFAULT_ENCRYPTION_KEY);
  const walletB = await createWallet(DEFAULT_ENCRYPTION_KEY);
  const railgunA = getEngine().wallets[walletA.id] as unknown as RailgunWallet;
  const { shieldRequest } = await createShieldRequest(
    {
      railgunAddress: walletA.railgunAddress,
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
  await waitForBalance(
    walletA.id,
    chain,
    railgunA,
    usdcAddress,
    TRANSFER_AMOUNT,
  );
  const transfer = await createPrivateTransfer({
    wallet: railgunA,
    chain,
    tokenAddress: usdcAddress,
    recipientAddress: walletB.railgunAddress,
    amount: TRANSFER_AMOUNT,
    encryptionKey: DEFAULT_ENCRYPTION_KEY,
  });
  const railgunIface = new ethers.Interface([
    `function transact(${RAILGUN_TXN}[] batch)`,
  ]);
  const engineData: string = transfer.contractTransaction.data;
  if (
    engineData.slice(0, 10) !== railgunIface.getFunction("transact")!.selector
  )
    throw new Error(
      `the SDK's calldata selector is ${engineData.slice(0, 10)}, not Railgun's transact`,
    );
  const [railgunBatch] = railgunIface.decodeFunctionData(
    "transact",
    engineData,
  );
  const batch = railgunBatch.map((t: ethers.Result) => {
    const [proof, merkleRoot, nullifiers, commitments, bp, unshieldPreimage] =
      t.toArray(true);
    return [
      proof,
      merkleRoot,
      nullifiers,
      commitments,
      [...bp, ethers.ZeroHash, []],
      unshieldPreimage,
    ];
  });
  const shape = `${batch[0][2].length}x${batch[0][3].length}`;
  const root = batch[0][1];

  for (const [fn, expected] of [
    ["transact", "none"],
    ["transactOwned", "ownerMismatch"],
  ]) {
    const got = await revertName(
      iface,
      payer,
      poolSol,
      iface.encodeFunctionData(fn, [batch]),
    );
    recordVerdict({
      fn,
      pass: got === "none",
      detail: `real ${shape} proof, root ${root}; reverted ${got} (expected ${expected}; transact now resolves against PoolSol's own root, transactOwned still has no owned circuit)`,
    });
  }

  await shutdownEngine();
  return verdicts.every((v) => v.pass) ? 0 : 1;
}

// The engine keeps handles open after shutdown, so the script exits explicitly (as pool-e2e.ts does).
main()
  .then((code) => process.exit(code))
  .catch((e) => {
    console.error(e);
    process.exit(2);
  });
