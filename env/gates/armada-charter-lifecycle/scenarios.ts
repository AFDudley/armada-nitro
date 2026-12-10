// ABOUTME: The FULL Ruling-6 live PoS acceptance chain -- shield, hub FROST-authorized Aave v3
// ABOUTME: waUSDC entry, depositFromNote, challenge/checkpoint/conclude, reclaim, SHIELD transfer
// ABOUTME: settlement, and scan+unshield -- against the real fixturenet, real proofs, real FROST.

/**
 * Drives the Charter channel-authorization stack -- `HubCustodianSol.sol`, `AdjudicatorSol.sol`,
 * `ConsensusAppSol.sol`, `PoolSol.sol` (env/armada-sol/) -- with real cryptography end to end,
 * against the live fixturenet (never Anvil, never a degenerate key), per armada-laconic
 * `labbook/2026-12-09-charter-full-dsl-and-nitro-scope.md` Ruling 6:
 *
 * - `hubCustodianExecute`: a real 2-of-3 FROST threshold signature (`frost-signer sign --format
 *   json`) authorizes `HubCustodianSol.execute`, which calls the custodian's own
 *   `rotateGroupKey` (`onlySelf`) back to its current key -- a genuine state-changing,
 *   FROST-gated call, not a view.
 * - `shield`: Alice shields two USDC notes into PoolSol (one per `depositFromNote` call below).
 * - `hubWrapAndShield`: the hub (real FROST `execute()`, four calls: USDC approve, real Aave v3
 *   `StataToken.deposit`, waUSDC approve, `PoolSol.shield`) wraps USDC into real `waUSDC` and
 *   shields it, demonstrating the yield leg of Ruling 6's chain.
 * - `depositFromNote` / `depositFromNoteTopUp`: `AdjudicatorSol.depositFromNote`, each a real
 *   plain `transact()` Groth16 proof whose SOLE output is a `ContractOwnedOutputRequest(owner:
 *   AdjudicatorSol, random, value)` (`@armada/sdk@2bd39a47`'s now-closed SDK gap) bound via
 *   `encodeDepositBinding(channelId, expectedHeld)`. The first funds the ledger channel from
 *   `held=0`; the second (`held>0` top-up) ALSO real-proves and sends a SECOND, real `2x1_owned`
 *   `transactOwned()` Groth16 proof (`depositMerge`, selector `0xe85da78c`'s own
 *   `depositMergeBinding`) merging the existing held note with the fresh deposit note into one
 *   new held note -- `AdjudicatorSol.sol`'s own fix (armada-laconic-mono @ `6a5ccb55f`) for the
 *   held>0 drop an earlier revision of this script documented and exercised as a real,
 *   structural bug. Also proves, via a live `staticCall`, that a mergeTx with its two
 *   nullifiers swapped (each now bound to the OTHER note, not its own) reverts `wrongNullifier`
 *   -- `PoolSol.ownedNullifierOf`'s injective per-leaf nullifier binding
 *   (`PoseidonT3(adjudicator, leafPositionOf(commitment))`), proven live, not by reasoning alone.
 * - `challenge` / `checkpoint` / `conclude`: the funded `[aliceEOA, hubCustodianSol]` LEDGER
 *   channel, `appDefinition = ConsensusAppSol`, carried through all three ForceMove transitions
 *   with a real unanimous candidate at every step, concluding on a REAL outcome (two zero-amount
 *   placeholder allocations plus an `AllocationType.GUARANTEE` allocation naming the virtual
 *   channel) -- Alice's real secp256k1 ECDSA signature recovers through `ecrecover`; the hub's
 *   real FROST signature is checked live through `HubCustodianSol.isValidSignature` ->
 *   `FROSTExternal.verifySignature` -> the EIP-1271 magic value.
 * - `virtualChallenge` / `virtualCheckpoint` / `virtualConclude`: a SECOND `[aliceEOA,
 *   hubCustodianSol]` channel (different `channelNonce`), concluding on an outcome of two
 *   `AllocationType.SHIELD` allocations (Alice's real settlement destination, plus a zero-amount
 *   placeholder) summing to the ledger channel's guaranteed amount -- the virtual channel
 *   `reclaim` below funds.
 * - `reclaim`: `AdjudicatorSol.reclaim`, a real `transactOwned()` (1x1_owned) Groth16 proof
 *   spending the ledger channel's FULL held collateral note (owned by `AdjudicatorSol` itself)
 *   into a NEW held note for the virtual channel -- `AllocationType.GUARANTEE` +
 *   `GuaranteeMetadata{left,right}`, settling the full guarantee (no ledger remainder).
 * - `transfer`: `AdjudicatorSol.transfer`, a real `transactOwned()` (1x1_owned) Groth16 proof
 *   spending the virtual channel's held note into ONE `AllocationType.SHIELD` payout note (the
 *   other allocation is the zero-amount placeholder, consuming no output slot) -- minting
 *   Alice's real settlement note in PoolSol.
 * - `scanSettlementNote` / `unshield`: Alice "scans" by reading `PoolSol.preimageOf` for the
 *   commitment her settlement note's npk/value predict (confirming the on-chain disclosure
 *   matches, not merely trusting local math), then unshields it with a real PLAIN `transact()`
 *   Groth16 proof (`transactOwned()` cannot unshield -- `UnshieldType.redirect` stays deferred
 *   per Ruling 3, and `transactOwned` hard-reverts any non-`none` unshield flag). Her settlement
 *   note's npk is `ownedNpk(<Alice's real masterPublicKey as a 32-byte field element>, random)`
 *   -- `@armada/sdk`'s `ownedNpk`/`ContractOwnedOutputRequest` primitive is deliberately generic
 *   over its "owner" field element (TransactNote's own `npk = Poseidon(masterPublicKey, random)`
 *   is the SAME formula with the owner specialized to a real wallet key), so reusing it here
 *   mints a note that is BOTH publicly disclosed (satisfying `transactOwned`'s "every output
 *   disclosed" requirement) AND spendable later by a real EdDSA-signed plain `transact()`, with
 *   no SDK changes needed.
 *
 * Prints one line `VERDICT <name> PASS|FAIL <detail>` per scenario, and exits non-zero on any
 * FAIL.
 */

import { ethers } from "hardhat";
import * as fs from "fs";
import { execFileSync } from "node:child_process";
import { buildPoseidon } from "circomlibjs";
import { loadAdjudicatorAbi } from "./adjudicator-abi";
import {
  TOKEN_TYPE_ERC20,
  poolInterface,
  treeRoot,
  merklePath,
  scanAllLeaves,
  toPositionalShieldRequest,
  type PoseidonHasher,
} from "./pool-tree";
import {
  deriveKeyset,
  buildShieldRequest,
  generateShieldPrivateKey,
  encodeDepositBinding,
  LocalSigner,
} from "@armada/sdk";
import { FilesystemArtifactSource } from "@armada/sdk/node";
import { createSnarkjsProver } from "@armada/sdk/prover";
import {
  prove,
  proveOwnedTransaction,
  ownedNpk,
  type BuildWitnessParams,
  type BuildOwnedWitnessParams,
} from "@armada/sdk/internal";

const MANIFEST_PATH = process.env.MANIFEST_PATH || "/env/manifest.json";
const FORGE_OUT_DIR = process.env.FORGE_OUT_DIR || "/src/armada-nitro/out";
const FROST_SHARE_DIR = process.env.FROST_SHARE_DIR || "/env";
const FROST_SIGNER = process.env.FROST_SIGNER || "frost-signer";
const POOLSOL_SOURCE =
  process.env.POOLSOL_SOURCE || "/src/armada-nitro/env/armada-sol/PoolSol.sol";
const CIRCUITS_BUILD_DIR =
  process.env.CIRCUITS_BUILD_DIR || "/src/armada-circuits/build";
const CHALLENGE_DURATION = 1000n; // seconds; long enough that checkpoint never races past it
const CHALLENGE_TURN = 1n;
const CHECKPOINT_TURN = 2n;
const CONCLUDE_TURN = 3n;

// PoolSol's deployed fee ratio (env/targets/fixturenet.json's armada_sol.{feeNum,feeDen}): every
// shield pays this fee, so a shielded note's spendable value is `amount - fee`, never the gross
// amount (Ruling 15: shield fees are themselves shielded to the treasury, not deducted silently).
const FEE_NUM = 1n;
const FEE_DEN = 200n;

const DEPOSIT_1_AMOUNT = ethers.parseUnits("20", 6);
// The held>0 top-up amount (merged into the ledger channel's held note by depositFromNoteTopUp).
const DEPOSIT_2_AMOUNT = ethers.parseUnits("5", 6);
const HUB_WRAP_AMOUNT = ethers.parseUnits("50", 6);

// AdjudicatorSol.sol's own `uint8 internal constant` AllocationType values.
const ALLOCATION_SIMPLE = 0;
const ALLOCATION_GUARANTEE = 2;
const ALLOCATION_SHIELD = 3;

const abiCoder = ethers.AbiCoder.defaultAbiCoder();

const verdicts: { fn: string; pass: boolean; detail: string }[] = [];
function recordVerdict(v: { fn: string; pass: boolean; detail: string }) {
  verdicts.push(v);
  console.log(`VERDICT ${v.fn} ${v.pass ? "PASS" : "FAIL"} ${v.detail}`);
}

/** Runs one step, recording a PASS verdict with `run`'s returned detail, or a FAIL verdict with
 * the thrown error and re-throwing (a later step can never recover meaningfully from an earlier
 * one's failure in this chain -- each step's inputs are the previous step's real on-chain
 * effects). */
async function attempt(fn: string, run: () => Promise<string>): Promise<void> {
  try {
    const detail = await run();
    recordVerdict({ fn, pass: true, detail });
  } catch (err) {
    recordVerdict({
      fn,
      pass: false,
      detail: err instanceof Error ? (err.stack ?? err.message) : String(err),
    });
    throw err;
  }
}

function loadHubCustodianAbi(): unknown[] {
  const path = `${FORGE_OUT_DIR}/HubCustodianSol.sol/HubCustodianSol.json`;
  const artifact = JSON.parse(fs.readFileSync(path, "utf-8"));
  if (!Array.isArray(artifact.abi))
    throw new Error(`${path} has no "abi" array -- not a forge artifact.`);
  return artifact.abi;
}

/** A real 2-of-3 FROST threshold signature over `message` (32-byte hex) from two of the
 * group's three key-share files the armada-frost-keygen job wrote, through this same image's
 * own frost-signer binary (tools/frost-signer; `sign --format json` prints exactly
 * HubCustodianSol.GroupSignature's field names: commitmentX, commitmentY, z). */
function frostSign(message: string): {
  commitmentX: bigint;
  commitmentY: bigint;
  z: bigint;
} {
  const out = execFileSync(
    FROST_SIGNER,
    [
      "sign",
      "--shares",
      `${FROST_SHARE_DIR}/share-1`,
      `${FROST_SHARE_DIR}/share-2`,
      "--message",
      message,
      "--format",
      "json",
    ],
    { encoding: "utf-8" },
  );
  const parsed = JSON.parse(out);
  return {
    commitmentX: BigInt(parsed.commitmentX),
    commitmentY: BigInt(parsed.commitmentY),
    z: BigInt(parsed.z),
  };
}

// AdjudicatorSol's own SingleAssetExit[] ABI shape (SingleAssetExit/AssetMetadata/Allocation),
// shared by `stateHash` (the full VariablePart) and `encodeOutcome` (the outcome alone, for
// `transfer`/`reclaim`'s raw-bytes `outcomeBytes`/`sourceOutcomeBytes`/`targetOutcomeBytes`
// params).
const SINGLE_ASSET_EXIT_ARRAY_TYPE =
  "tuple(address asset, tuple(uint8 assetType, bytes metadata) assetMetadata, tuple(bytes32 destination, uint256 amount, uint8 allocationType, bytes metadata)[] allocations)[]";

function encodeOutcome(outcome: unknown[]): string {
  return abiCoder.encode([SINGLE_ASSET_EXIT_ARRAY_TYPE], [outcome]);
}

/** AdjudicatorSol.sol's own `stateHashOf`: keccak256(abi.encode(channelId, appData, outcome,
 * turnNum, isFinal)). */
function stateHash(
  channelId: string,
  vp: {
    outcome: unknown[];
    appData: string;
    turnNum: bigint;
    isFinal: boolean;
  },
): string {
  const encoded = abiCoder.encode(
    ["bytes32", "bytes", SINGLE_ASSET_EXIT_ARRAY_TYPE, "uint48", "bool"],
    [channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal],
  );
  return ethers.keccak256(encoded);
}

/** A fresh 16-byte note random, hex, no `0x` prefix -- `@armada/sdk`'s `WitnessInput.random`
 * convention (armada-sol-scenario's own owned-note scenario uses the same form). */
function freshRandomHex(): string {
  return ethers.hexlify(ethers.randomBytes(16)).slice(2);
}

function toBig(hex: string): bigint {
  return BigInt(`0x${hex}`);
}

/** `ownedNpk`/`ContractOwnedOutputRequest.owner` is typed as an address (`0x${string}`) but is
 * really just a field element fed into `Poseidon([owner, random])` -- `BigInt(owner)` does not
 * truncate to 20 bytes, so a full 32-byte field element (e.g. a real wallet's `masterPublicKey`)
 * is as valid an "owner" as a real EVM address. Alice's settlement note (the `transfer`
 * scenario's SHIELD payout) uses exactly this: `owner = asOwnerField(aliceKeyset.masterPublicKey)`
 * produces the SAME npk formula `TransactNote.getNotePublicKey()` uses for a real wallet note, so
 * the note is spendable later by a genuine EdDSA-signed plain `transact()` (`unshield` below) --
 * no SDK changes needed, since the primitive was always this general.
 */
function asOwnerField(value: bigint): `0x${string}` {
  return `0x${value.toString(16).padStart(64, "0")}` as `0x${string}`;
}

/** PoolSol's own `hashPreimage`: `PoseidonT4.poseidon([npk, tokenAddress, value])` -- the SAME
 * 3-ary Poseidon commitment formula `scanAllLeaves`'s `Shield`-log reconstruction already uses.
 * Needed to compute `transferBindingOf`'s `currentHolding` (the channel's currently-held
 * commitment HASH, which `AdjudicatorSol.holdings` keeps as an `internal` mapping with no public
 * accessor) independently, from the npk/value this script already tracks for that note. */
function computeCommitment(
  poseidon: PoseidonHasher,
  npk: bigint,
  tokenAddress: string,
  value: bigint,
): bigint {
  return BigInt(
    poseidon.F.toString(poseidon([npk, BigInt(tokenAddress), value])),
  );
}

// Plain-shape (non-owned) artifacts: the baked-in release (v0.1.0-dev) keeps circom's raw
// compiler output layout (<shape>/main_<shape>_js/main_<shape>.wasm), not the packaged flat
// layout `FilesystemArtifactSource` expects (armada-sol-scenario's own `transact` scenario
// comment) -- a tiny inline ArtifactSource reads that nested path directly.
function plainArtifacts() {
  return {
    async resolve(shape: { nullifiers: number; commitments: number }) {
      const key = `${shape.nullifiers}x${shape.commitments}`;
      const dir = `${CIRCUITS_BUILD_DIR}/${key}`;
      const wasm = fs.readFileSync(`${dir}/main_${key}_js/main_${key}.wasm`);
      const zkey = fs.readFileSync(`${dir}/final.zkey`);
      const vkeyRaw = fs.readFileSync(`${dir}/vkey.json`);
      const vkey = JSON.parse(vkeyRaw.toString("utf-8"));
      return { wasm, zkey, vkey, vkeyRaw };
    },
  };
}

async function main() {
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf-8"));
  const hubCustodianAddr: string = manifest.charterHubCustodian.hubCustodianSol;
  const groupKeyX: bigint = BigInt(manifest.charterHubCustodian.groupKeyX);
  const groupKeyY: bigint = BigInt(manifest.charterHubCustodian.groupKeyY);
  const consensusAppAddr: string = manifest.charterConsensusApp.consensusAppSol;
  const adjudicatorAddr: string = manifest.charterAdjudicatorSol.adjudicatorSol;
  const poolSol: string = manifest.armadaSol.pool;
  const usdcAddress: string = manifest.armada.usdc;
  const waUsdcAddress: string = manifest.assets.waUSDC;
  const deployBlock: number = manifest.armadaSol.deployBlock ?? 0;

  const poolIface = poolInterface(
    ethers,
    fs.readFileSync(POOLSOL_SOURCE, "utf-8"),
  );
  // Owned-shape (transactOwned) artifacts: the packaged release's flat layout
  // (<shape>_owned/main_<shape>_owned.wasm), driven by the merged manifest.json fetch()/
  // fetch_owned() baked into the image (armada-sol-scenario's own "transactOwned" scenario
  // comment; this is the SAME release, just resolved fresh per call here).
  function ownedArtifacts() {
    const ownedManifest = JSON.parse(
      fs.readFileSync(`${CIRCUITS_BUILD_DIR}/manifest.json`, "utf-8"),
    );
    return new FilesystemArtifactSource(CIRCUITS_BUILD_DIR, {
      manifest: ownedManifest,
    });
  }

  const hubCustodian = new ethers.Contract(
    hubCustodianAddr,
    loadHubCustodianAbi(),
    ethers.provider,
  );
  const adjudicator = new ethers.Contract(
    adjudicatorAddr,
    loadAdjudicatorAbi(),
    ethers.provider,
  );
  const pool = new ethers.Contract(poolSol, poolIface, ethers.provider);
  const usdc = await ethers.getContractAt("MockUSDCV2", usdcAddress);
  const stataIface = new ethers.Interface([
    "function approve(address spender, uint256 amount) returns (bool)",
    "function deposit(uint256 assets, address receiver) returns (uint256)",
    "function balanceOf(address account) view returns (uint256)",
  ]);
  const waUsdc = new ethers.Contract(
    waUsdcAddress,
    stataIface,
    ethers.provider,
  );
  const poseidon = await buildPoseidon();

  // A single real PoolSol log, among the receipt's own, matching `match` -- shared by every
  // step below that needs to read back a Shield/Transact/TransactOwned event PoolSol emitted
  // (directly, or from inside a HubCustodianSol.execute()/AdjudicatorSol.depositFromNote/
  // transfer/reclaim sub-call, whose logs land in the SAME receipt at PoolSol's address). A
  // non-PoolSol log (e.g. a USDC Transfer in the same receipt) throws on parseLog and is
  // skipped rather than treated as "not found".
  function findPoolEvent(
    receipt: ethers.ContractTransactionReceipt,
    match: (parsed: ethers.LogDescription) => boolean,
  ): ethers.LogDescription | undefined {
    for (const log of receipt.logs) {
      try {
        const parsed = poolIface.parseLog(log);
        if (parsed && match(parsed)) return parsed;
      } catch {
        continue;
      }
    }
    return undefined;
  }

  /** A real staticcall first (an `eth_call`, which the node returns revert DATA for, unlike
   * hardhat's `eth_estimateGas` wrapping, which surfaces only an opaque "execution reverted"),
   * decoded against `adjudicator.interface`'s own custom errors -- AdjudicatorSol's own
   * `poolCallFailed()` swallows PoolSol's inner revert reason (no data forwarded), so the
   * BEST available diagnostic here is "which of AdjudicatorSol's OWN checks rejected this
   * call", which this surfaces loudly instead of leaving a step to fail opaquely. Only once
   * the static call succeeds does this broadcast the real transaction.
   */
  async function callAndSend(
    contract: ethers.Contract,
    fn: string,
    args: readonly unknown[],
  ): Promise<ethers.ContractTransactionReceipt> {
    const bound = contract.getFunction(fn);
    try {
      await bound.staticCall(...args);
    } catch (err) {
      const e = err as {
        shortMessage?: string;
        reason?: string;
        data?: string;
        revert?: { name: string; args: unknown[] };
      };
      const decoded =
        e.revert?.name ??
        (e.data ? adjudicator.interface.parseError(e.data)?.name : undefined) ??
        (e.data ? poolIface.parseError(e.data)?.name : undefined);
      throw new Error(
        `${fn} staticCall reverted: decoded=${decoded ?? "<undecoded>"} reason=${e.reason ?? "<none>"} ` +
          `shortMessage=${e.shortMessage ?? String(err)} data=${e.data ?? "<none>"}`,
      );
    }
    const receipt = await (await bound(...args)).wait();
    if (!receipt || receipt.status !== 1) throw new Error(`${fn}: tx reverted`);
    return receipt;
  }

  const signers = await ethers.getSigners();
  const byAddress = (a: string) => {
    const s = signers.find((x) => x.address.toLowerCase() === a.toLowerCase());
    if (!s) throw new Error(`${a} is not among the hub network's signers`);
    return s;
  };
  // Any funded account may broadcast execute/challenge/checkpoint/conclude/depositFromNote/
  // transfer/reclaim (ForceMove and the adjudicator's note-native entry points never require the
  // sender to be a channel participant, only the embedded signatures/proofs); the payer account
  // is already funded for gas (funding.py's own target).
  const payer = byAddress(manifest.testAccounts[0].address);
  const broadcaster = payer;

  // ── 0. HubCustodianSol.execute(): a real FROST-authorized call, round-tripping the SAME group
  // key through rotateGroupKey (onlySelf) -- a genuine state-changing call with a real 2-of-3
  // threshold signature, not a no-op view.
  async function hubExecute(
    target: string,
    data: string,
  ): Promise<ethers.ContractTransactionReceipt> {
    const nonceBefore: bigint = await hubCustodian.nonce();
    const opHash: string = await hubCustodian.operationHash(
      nonceBefore,
      target,
      0n,
      data,
    );
    const sig = frostSign(opHash);
    const receipt = await (
      await broadcaster.sendTransaction({
        to: hubCustodianAddr,
        data: hubCustodian.interface.encodeFunctionData("execute", [
          target,
          0n,
          data,
          {
            commitmentX: sig.commitmentX,
            commitmentY: sig.commitmentY,
            z: sig.z,
          },
        ]),
      })
    ).wait();
    if (!receipt || receipt.status !== 1)
      throw new Error(`hubExecute(${target}): tx reverted`);
    return receipt;
  }

  await attempt("hubCustodianExecute", async () => {
    const nonceBefore: bigint = await hubCustodian.nonce();
    const data = hubCustodian.interface.encodeFunctionData("rotateGroupKey", [
      groupKeyX,
      groupKeyY,
    ]);
    const opHash: string = await hubCustodian.operationHash(
      nonceBefore,
      hubCustodianAddr,
      0n,
      data,
    );
    const receipt = await hubExecute(hubCustodianAddr, data);
    const nonceAfter: bigint = await hubCustodian.nonce();
    const xAfter: bigint = await hubCustodian.groupKeyX();
    const yAfter: bigint = await hubCustodian.groupKeyY();
    if (
      !(
        nonceAfter === nonceBefore + 1n &&
        xAfter === groupKeyX &&
        yAfter === groupKeyY
      )
    )
      throw new Error(
        `nonce ${nonceBefore} -> ${nonceAfter}; groupKey (${xAfter},${yAfter}) != expected (${groupKeyX},${groupKeyY})`,
      );
    return (
      `tx ${receipt.hash}; real 2-of-3 FROST signature over operationHash ${opHash}; ` +
      `nonce ${nonceBefore} -> ${nonceAfter}; rotateGroupKey (same key) executed via execute()`
    );
  });

  // ── Identities: Alice's channel-signing EOA (ECDSA) AND her separate shielded-pool identity
  // (masterPublicKey/viewingKey/spendKey) -- two independent key systems for the same test user.
  const alice = ethers.Wallet.createRandom();
  const aliceRootSecret = ethers.randomBytes(32);
  const aliceKeyset = await deriveKeyset(aliceRootSecret);
  const aliceSigner = await LocalSigner.fromRootSecret(aliceRootSecret);
  const aliceSenderContext = {
    masterPublicKey: aliceKeyset.masterPublicKey,
    viewingPublicKey: aliceKeyset.viewingPublicKey,
    viewingPrivateKey: aliceKeyset.viewingPrivateKey,
    nullifyingKey: aliceKeyset.nullifyingKey,
    spendingPublicKey: aliceKeyset.spendingPublicKey,
    senderAddress: aliceKeyset.shieldedAddress,
  };

  // ── A. Shield: two USDC notes for Alice (one per depositFromNote call below). Each shield
  // pays PoolSol's deployed fee ratio (FEE_NUM/FEE_DEN, Ruling 15), so the note's spendable
  // value is `amount - fee`, never the gross shielded amount.
  async function shieldForAlice(
    amount: bigint,
  ): Promise<{ random: string; noteValue: bigint; position: number }> {
    const { shieldRequest, random } = await buildShieldRequest(
      {
        shieldedAddress: aliceKeyset.shieldedAddress,
        amount,
        tokenAddress: usdcAddress,
      },
      generateShieldPrivateKey(),
    );
    await (await usdc.connect(payer).approve(poolSol, amount)).wait();
    const receipt = await (
      await pool.connect(payer).getFunction("shield")(
        [toPositionalShieldRequest(shieldRequest)],
        ethers.ZeroAddress,
      )
    ).wait();
    const event = findPoolEvent(receipt!, (e) => e.name === "Shield");
    if (!event)
      throw new Error("shieldForAlice: no Shield event in the receipt");
    return {
      random,
      noteValue: amount - (amount * FEE_NUM) / FEE_DEN,
      position: Number(event.args.startPosition),
    };
  }

  let deposit1Note!: { random: string; noteValue: bigint; position: number };
  let deposit2Note!: { random: string; noteValue: bigint; position: number };
  await attempt("shield", async () => {
    deposit1Note = await shieldForAlice(DEPOSIT_1_AMOUNT);
    deposit2Note = await shieldForAlice(DEPOSIT_2_AMOUNT);
    return (
      `shielded 2 USDC notes for alice: ${deposit1Note.noteValue} (at leaf ${deposit1Note.position}) ` +
      `+ ${deposit2Note.noteValue} (at leaf ${deposit2Note.position})`
    );
  });

  // ── B. Hub enters real Aave v3 waUSDC (StataToken) and shields it, all via real FROST
  // execute(): USDC approve -> StataToken.deposit -> waUSDC approve -> PoolSol.shield.
  await attempt("hubWrapAndShield", async () => {
    // Test setup: capitalize the hub with USDC to wrap (a real deployment's hub accumulates this
    // from shielded USDC it custodies; this script just funds it directly from the payer).
    await (
      await usdc.connect(payer).transfer(hubCustodianAddr, HUB_WRAP_AMOUNT)
    ).wait();
    await hubExecute(
      usdcAddress,
      usdc.interface.encodeFunctionData("approve", [
        waUsdcAddress,
        HUB_WRAP_AMOUNT,
      ]),
    );
    await hubExecute(
      waUsdcAddress,
      stataIface.encodeFunctionData("deposit", [
        HUB_WRAP_AMOUNT,
        hubCustodianAddr,
      ]),
    );
    const shares: bigint = await waUsdc.balanceOf(hubCustodianAddr);
    if (shares <= 0n)
      throw new Error("StataToken.deposit minted zero waUSDC shares");
    await hubExecute(
      waUsdcAddress,
      stataIface.encodeFunctionData("approve", [poolSol, shares]),
    );
    const npk = ethers.toBeHex(toBig(freshRandomHex()), 32);
    const shieldReq = [
      [npk, [TOKEN_TYPE_ERC20, waUsdcAddress, 0n], shares],
      [[ethers.ZeroHash, ethers.ZeroHash, ethers.ZeroHash], ethers.ZeroHash],
    ];
    const data = poolIface.encodeFunctionData("shield", [
      [shieldReq],
      ethers.ZeroAddress,
    ]);
    const receipt = await hubExecute(poolSol, data);
    const event = findPoolEvent(
      receipt,
      (e) =>
        e.name === "Shield" &&
        (e.args.commitments[0][1][1] as string).toLowerCase() ===
          waUsdcAddress.toLowerCase(),
    );
    if (!event)
      throw new Error("hubWrapAndShield: no waUSDC Shield event found");
    return (
      `wrapped ${HUB_WRAP_AMOUNT} USDC -> ${shares} real Aave v3 waUSDC (StataToken) shares via ` +
      `real 2-of-3 FROST execute(), shielded into PoolSol (tx ${receipt.hash})`
    );
  });

  // ── C. depositFromNote: a real plain transact() proof whose SOLE output is a contract-owned
  // deposit note, bound to this exact channel/expectedHeld via encodeDepositBinding.
  const ledgerFixedPart = {
    participants: [alice.address, hubCustodianAddr],
    channelNonce: BigInt(Date.now()),
    appDefinition: consensusAppAddr,
    challengeDuration: CHALLENGE_DURATION,
  };
  const virtualFixedPart = {
    participants: [alice.address, hubCustodianAddr],
    channelNonce: BigInt(Date.now()) + 1n,
    appDefinition: consensusAppAddr,
    challengeDuration: CHALLENGE_DURATION,
  };
  const ledgerChannelId: string =
    await adjudicator.getChannelId(ledgerFixedPart);
  const virtualChannelId: string =
    await adjudicator.getChannelId(virtualFixedPart);

  async function depositOnce(
    note: { random: string; noteValue: bigint; position: number },
    expectedHeld: bigint,
    depositRandomHex: string,
  ): Promise<{ newHeld: bigint; position: number }> {
    const leaves = await scanAllLeaves(pool, poolIface, poseidon, deployBlock);
    const merkleRoot = BigInt(await pool.merkleRoot());
    const treeNumber = Number(await pool.treeNumber());
    const path = merklePath(poseidon, leaves, note.position);
    const witness: BuildWitnessParams = {
      inputs: [
        {
          random: note.random,
          value: note.noteValue,
          position: note.position,
          merkleProofElements: path,
        },
      ],
      outputs: [
        {
          kind: "contractOwned",
          owner: adjudicatorAddr as `0x${string}`,
          random: toBig(depositRandomHex),
          value: note.noteValue,
        },
      ],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      signer: aliceSigner,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: note.noteValue,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      adaptContract: adjudicatorAddr as `0x${string}`,
      adaptParams: encodeDepositBinding(ledgerChannelId, expectedHeld),
    };
    const prover = createSnarkjsProver();
    try {
      const handle = await prove({
        witness,
        artifacts: plainArtifacts(),
        prover,
        poolAddress: poolSol as `0x${string}`,
      });
      const calldata = handle.toTransactCalldata();
      const decoded = poolIface.decodeFunctionData("transact", calldata.data);
      // `decoded[0]` is an ethers `Result` (frozen/proxied, extends Array but refuses in-place
      // mutation) -- re-encoding it directly into another call makes ethers' own tuple walker
      // throw ("Cannot assign to read only property") when it tries to normalize the array
      // in place. `toArray(true)` deep-converts every nested Result (including the nested
      // Transaction/BoundParams/SnarkProof tuples) into a plain, mutable array first.
      const decodedTransactions = (decoded[0] as ethers.Result).toArray(true);
      const receipt = await callAndSend(
        adjudicator.connect(broadcaster) as typeof adjudicator,
        "depositFromNote",
        [
          ledgerChannelId,
          expectedHeld,
          toBig(depositRandomHex),
          0n,
          decodedTransactions,
          [],
        ],
      );
      const transactLog = findPoolEvent(receipt, (e) => e.name === "Transact");
      if (!transactLog)
        throw new Error("depositFromNote: no Transact event in the receipt");
      return {
        newHeld: expectedHeld + note.noteValue,
        position: Number(transactLog.args.startPosition),
      };
    } finally {
      await prover.close();
    }
  }

  const depositRandom1 = freshRandomHex();
  const depositRandom2 = freshRandomHex();
  let ledgerHeld = 0n;
  let heldNotePosition = -1;
  let heldNoteRandom = depositRandom1;

  await attempt("depositFromNote", async () => {
    const result = await depositOnce(deposit1Note, 0n, depositRandom1);
    ledgerHeld = result.newHeld;
    heldNotePosition = result.position;
    const onChainHeld: bigint = await adjudicator.heldValue(
      usdcAddress,
      ledgerChannelId,
    );
    if (onChainHeld !== ledgerHeld)
      throw new Error(
        `heldValue() reads ${onChainHeld}, expected ${ledgerHeld}`,
      );
    return (
      `channelId ${ledgerChannelId}; held 0 -> ${ledgerHeld} USDC via a real plain transact() ` +
      `proof whose sole output is ContractOwnedOutputRequest(owner: AdjudicatorSol, random: ` +
      `0x${depositRandom1}), bound via encodeDepositBinding(channelId, 0)`
    );
  });

  // depositFromNoteTopUp (held>0): a REAL top-up. `depositFromNote` runs the plain deposit
  // `transactions` through a real `pool.transact()` call FIRST -- which records the POST-deposit
  // root into `rootHistory` immediately, inside the SAME top-level call -- then `mergeTx`
  // (`depositMerge`, a real `2x1_owned` `transactOwned()` Groth16 proof, computed against that
  // exact post-deposit root) spends `[oldCommitment, depositCommitment]` into one
  // `mergedCommitment`, strictly bound via `pool.ownedNullifierOf(adjudicator, <commitment>)`
  // (injective per-leaf nullifiers, `PoolSol`'s own `leafRecorded`/`leafPos` duplicate-commitment
  // check) and `depositMergeBinding(channelId, oldCommitment, depositCommitment)` -- AdjudicatorSol
  // .sol's own fix (armada-laconic-mono @ `6a5ccb55f`) for the held>0 drop an earlier revision of
  // this script documented and exercised as a real, structural bug.
  await attempt("depositFromNoteTopUp", async () => {
    const note = deposit2Note;
    const expectedHeld = ledgerHeld;
    const oldLeafIndex = heldNotePosition;
    const oldCommitment = ethers.toBeHex(
      computeCommitment(
        poseidon,
        ownedNpk(adjudicatorAddr as `0x${string}`, toBig(heldNoteRandom)),
        usdcAddress,
        expectedHeld,
      ),
      32,
    );

    // Step 1: build + prove the plain deposit transact() -- the SAME shape the first deposit
    // uses, bound to THIS channel's current `expectedHeld` via encodeDepositBinding.
    const leavesBeforeDeposit = await scanAllLeaves(
      pool,
      poolIface,
      poseidon,
      deployBlock,
    );
    const preDepositRoot = BigInt(await pool.merkleRoot());
    const treeNumber = Number(await pool.treeNumber());
    const depositWitness: BuildWitnessParams = {
      inputs: [
        {
          random: note.random,
          value: note.noteValue,
          position: note.position,
          merkleProofElements: merklePath(
            poseidon,
            leavesBeforeDeposit,
            note.position,
          ),
        },
      ],
      outputs: [
        {
          kind: "contractOwned",
          owner: adjudicatorAddr as `0x${string}`,
          random: toBig(depositRandom2),
          value: note.noteValue,
        },
      ],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      signer: aliceSigner,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: note.noteValue,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot: preDepositRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      adaptContract: adjudicatorAddr as `0x${string}`,
      adaptParams: encodeDepositBinding(ledgerChannelId, expectedHeld),
    };
    const plainProver = createSnarkjsProver();
    let depositTransactions: unknown[];
    try {
      const handle = await prove({
        witness: depositWitness,
        artifacts: plainArtifacts(),
        prover: plainProver,
        poolAddress: poolSol as `0x${string}`,
      });
      const decoded = poolIface.decodeFunctionData(
        "transact",
        handle.toTransactCalldata().data,
      );
      depositTransactions = (decoded[0] as ethers.Result).toArray(true);
    } finally {
      await plainProver.close();
    }

    // Step 2: the exact post-depositTx tree -- depositCommitment inserts at the CURRENT
    // nextLeafIndex (the deposit's single-tx batch mints exactly one leaf), computed locally
    // with pool-tree.ts's own incremental-tree math (the SAME math PoolSol.insertLeaf uses).
    const depositCommitmentBig = computeCommitment(
      poseidon,
      ownedNpk(adjudicatorAddr as `0x${string}`, toBig(depositRandom2)),
      usdcAddress,
      note.noteValue,
    );
    const depositCommitment = ethers.toBeHex(depositCommitmentBig, 32);
    const depositLeafIndex = Number(await pool.nextLeafIndex());
    const postDepositLeaves = [...leavesBeforeDeposit, depositCommitmentBig];
    const postDepositRoot = treeRoot(poseidon, postDepositLeaves);

    // Step 3: the live contract's own depositMergeBinding view -- never just computed locally.
    const mergeBinding = (await adjudicator.depositMergeBinding(
      ledgerChannelId,
      oldCommitment,
      depositCommitment,
    )) as string;

    // Step 4: a REAL 2x1_owned Groth16 proof spending [oldCommitment, depositCommitment] against
    // the post-deposit root, minting one mergedCommitment -- strictly bound via `ownerField`
    // (the SAME Poseidon(ownerField, leafIndex) formula `pool.ownedNullifierOf` checks on chain)
    // and `mergeBinding`.
    const mergedRandomHex = freshRandomHex();
    const mergeWitness: BuildOwnedWitnessParams = {
      inputs: [
        {
          random: heldNoteRandom,
          value: expectedHeld,
          position: oldLeafIndex,
          merkleProofElements: merklePath(
            poseidon,
            postDepositLeaves,
            oldLeafIndex,
          ),
        },
        {
          random: depositRandom2,
          value: note.noteValue,
          position: depositLeafIndex,
          merkleProofElements: merklePath(
            poseidon,
            postDepositLeaves,
            depositLeafIndex,
          ),
        },
      ],
      outputs: [
        {
          kind: "contractOwned",
          owner: adjudicatorAddr as `0x${string}`,
          random: toBig(mergedRandomHex),
          value: expectedHeld + note.noteValue,
        },
      ],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: expectedHeld + note.noteValue,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot: postDepositRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      adaptContract: adjudicatorAddr as `0x${string}`,
      adaptParams: mergeBinding as `0x${string}`,
      ownerField: asOwnerField(BigInt(adjudicatorAddr)),
    };
    const ownedProver = createSnarkjsProver();
    let mergeTransactions: unknown[];
    try {
      const handle = await proveOwnedTransaction({
        witness: mergeWitness,
        artifacts: ownedArtifacts(),
        prover: ownedProver,
        poolAddress: poolSol as `0x${string}`,
      });
      const decoded = poolIface.decodeFunctionData(
        "transactOwned",
        handle.toTransactCalldata().data,
      );
      mergeTransactions = (decoded[0] as ethers.Result).toArray(true);
    } finally {
      await ownedProver.close();
    }

    // Negative discrimination: a tampered mergeTx with its two nullifiers SWAPPED (each now "a
    // different note's nullifier" in the other's slot) must revert wrongNullifier() --
    // AdjudicatorSol.depositMerge checks this BEFORE it ever calls the pool's own proof
    // verification, so the staticCall below never reaches a real Groth16 check -- proven live,
    // not by reasoning alone.
    const realTx = mergeTransactions[0] as unknown[];
    const realNullifiers = realTx[2] as string[];
    const tamperedTx = [...realTx];
    tamperedTx[2] = [realNullifiers[1], realNullifiers[0]];
    try {
      await adjudicator
        .getFunction("depositFromNote")
        .staticCall(
          ledgerChannelId,
          expectedHeld,
          toBig(depositRandom2),
          toBig(mergedRandomHex),
          depositTransactions,
          [tamperedTx],
        );
      throw new Error(
        "depositFromNote staticCall with swapped mergeTx nullifiers unexpectedly succeeded",
      );
    } catch (err) {
      const e = err as { data?: string; shortMessage?: string };
      const decoded = e.data
        ? adjudicator.interface.parseError(e.data)?.name
        : undefined;
      if (decoded !== "wrongNullifier")
        throw new Error(
          `expected a wrongNullifier revert from the swapped-nullifier mergeTx, got ` +
            `${decoded ?? e.shortMessage ?? String(err)}`,
        );
    }

    // Step 5: the REAL depositFromNote call.
    const receipt = await callAndSend(
      adjudicator.connect(broadcaster) as typeof adjudicator,
      "depositFromNote",
      [
        ledgerChannelId,
        expectedHeld,
        toBig(depositRandom2),
        toBig(mergedRandomHex),
        depositTransactions,
        mergeTransactions,
      ],
    );
    const transactOwnedLog = findPoolEvent(
      receipt,
      (e) => e.name === "TransactOwned",
    );
    if (!transactOwnedLog)
      throw new Error(
        "depositFromNoteTopUp: no TransactOwned event in the receipt",
      );
    const newHeld = expectedHeld + note.noteValue;
    const onChainHeld: bigint = await adjudicator.heldValue(
      usdcAddress,
      ledgerChannelId,
    );
    if (onChainHeld !== newHeld)
      throw new Error(`heldValue() reads ${onChainHeld}, expected ${newHeld}`);

    ledgerHeld = newHeld;
    heldNotePosition = Number(transactOwnedLog.args.startPosition);
    heldNoteRandom = mergedRandomHex;

    return (
      `channelId ${ledgerChannelId}; held ${expectedHeld} -> ${ledgerHeld} USDC via a real ` +
      `2x1_owned transactOwned() merge proof (oldCommitment@${oldLeafIndex} + depositCommitment@` +
      `${depositLeafIndex} -> mergedCommitment@${heldNotePosition}); swapped-nullifier mergeTx ` +
      `confirmed wrongNullifier() live`
    );
  });

  // ── D. challenge -> checkpoint -> conclude, run on BOTH channels: the LEDGER channel
  // concludes on a real outcome (two zero-amount placeholders + a GUARANTEE naming the virtual
  // channel); the VIRTUAL channel concludes on a real outcome (two SHIELD allocations summing to
  // the guaranteed amount) that `reclaim` below funds and `transfer` settles.
  const aliceLedgerNpk = ethers.hexlify(ethers.randomBytes(32));
  const hubLedgerNpk = ethers.hexlify(ethers.randomBytes(32));
  const bobPlaceholderNpk = ethers.hexlify(ethers.randomBytes(32));
  const settlementRandomHex = freshRandomHex();
  const aliceSettlementNpk = ethers.toBeHex(
    ownedNpk(
      asOwnerField(aliceKeyset.masterPublicKey),
      toBig(settlementRandomHex),
    ),
    32,
  );

  const ledgerFinalOutcome = [
    {
      asset: usdcAddress,
      assetMetadata: { assetType: 0, metadata: "0x" },
      allocations: [
        {
          destination: aliceLedgerNpk,
          amount: 0n,
          allocationType: ALLOCATION_SIMPLE,
          metadata: "0x",
        },
        {
          destination: hubLedgerNpk,
          amount: 0n,
          allocationType: ALLOCATION_SIMPLE,
          metadata: "0x",
        },
        {
          destination: virtualChannelId,
          amount: ledgerHeld,
          allocationType: ALLOCATION_GUARANTEE,
          metadata: abiCoder.encode(
            ["bytes32", "bytes32"],
            [aliceLedgerNpk, hubLedgerNpk],
          ),
        },
      ],
    },
  ];
  const virtualFinalOutcome = [
    {
      asset: usdcAddress,
      assetMetadata: { assetType: 0, metadata: "0x" },
      allocations: [
        {
          destination: aliceSettlementNpk,
          amount: ledgerHeld,
          allocationType: ALLOCATION_SHIELD,
          metadata: "0x",
        },
        {
          destination: bobPlaceholderNpk,
          amount: 0n,
          allocationType: ALLOCATION_SHIELD,
          metadata: "0x",
        },
      ],
    },
  ];

  const aliceSig = (digest: string) => {
    const sig = alice.signingKey.sign(digest);
    return { v: sig.v, r: sig.r, s: sig.s, raw: "0x" };
  };
  const hubSig = (digest: string) => {
    const sig = frostSign(digest);
    return {
      v: 0,
      r: ethers.ZeroHash,
      s: ethers.ZeroHash,
      raw: abiCoder.encode(
        ["uint256", "uint256", "uint256"],
        [sig.commitmentX, sig.commitmentY, sig.z],
      ),
    };
  };
  const parseEvent = (
    receipt: ethers.ContractTransactionReceipt,
    name: string,
  ) =>
    receipt.logs
      .map((l) => {
        try {
          return adjudicator.interface.parseLog(l);
        } catch {
          return null;
        }
      })
      .find((p) => p?.name === name);

  async function runLifecycle(
    fixedPart: {
      participants: string[];
      channelNonce: bigint;
      appDefinition: string;
      challengeDuration: bigint;
    },
    channelId: string,
    finalOutcome: unknown[],
    names: { challenge: string; checkpoint: string; conclude: string },
  ): Promise<void> {
    const variablePart = (
      turnNum: bigint,
      isFinal: boolean,
      outcome: unknown[],
    ) => ({
      outcome,
      appData: "0x",
      turnNum,
      isFinal,
    });

    await attempt(names.challenge, async () => {
      const vp = variablePart(CHALLENGE_TURN, false, []);
      const h = stateHash(channelId, vp);
      const candidate = { variablePart: vp, sigs: [aliceSig(h), hubSig(h)] };
      const challengeDigest = ethers.keccak256(
        abiCoder.encode(["bytes32", "string"], [h, "forceMove"]),
      );
      const receipt = await (
        await broadcaster.sendTransaction({
          to: adjudicatorAddr,
          data: adjudicator.interface.encodeFunctionData("challenge", [
            fixedPart,
            [],
            candidate,
            aliceSig(challengeDigest),
          ]),
        })
      ).wait();
      const log = receipt && parseEvent(receipt, "ChallengeRegistered");
      if (
        !receipt ||
        receipt.status !== 1 ||
        !log ||
        log.args.channelId !== channelId
      )
        throw new Error("challenge: no matching ChallengeRegistered event");
      return `tx ${receipt.hash}; channelId ${channelId}; ChallengeRegistered finalizesAt ${log.args.finalizesAt}`;
    });

    await attempt(names.checkpoint, async () => {
      const vp = variablePart(CHECKPOINT_TURN, false, []);
      const h = stateHash(channelId, vp);
      const candidate = { variablePart: vp, sigs: [aliceSig(h), hubSig(h)] };
      const receipt = await (
        await broadcaster.sendTransaction({
          to: adjudicatorAddr,
          data: adjudicator.interface.encodeFunctionData("checkpoint", [
            fixedPart,
            [],
            candidate,
          ]),
        })
      ).wait();
      const log = receipt && parseEvent(receipt, "ChallengeCleared");
      if (!receipt || receipt.status !== 1 || !log || log.args[0] !== channelId)
        throw new Error("checkpoint: no matching ChallengeCleared event");
      return `tx ${receipt.hash}; ChallengeCleared turnNum ${log.args[1]}`;
    });

    await attempt(names.conclude, async () => {
      const vp = variablePart(CONCLUDE_TURN, true, finalOutcome);
      const h = stateHash(channelId, vp);
      const candidate = { variablePart: vp, sigs: [aliceSig(h), hubSig(h)] };
      const receipt = await (
        await broadcaster.sendTransaction({
          to: adjudicatorAddr,
          data: adjudicator.interface.encodeFunctionData("conclude", [
            fixedPart,
            candidate,
          ]),
        })
      ).wait();
      const log = receipt && parseEvent(receipt, "Concluded");
      if (!receipt || receipt.status !== 1 || !log || log.args[0] !== channelId)
        throw new Error("conclude: no matching Concluded event");
      return `tx ${receipt.hash}; Concluded at ${log.args[1]}; real outcome with ${(finalOutcome[0] as { allocations: unknown[] }).allocations.length} allocations`;
    });
  }

  await runLifecycle(ledgerFixedPart, ledgerChannelId, ledgerFinalOutcome, {
    challenge: "challenge",
    checkpoint: "checkpoint",
    conclude: "conclude",
  });
  await runLifecycle(virtualFixedPart, virtualChannelId, virtualFinalOutcome, {
    challenge: "virtualChallenge",
    checkpoint: "virtualCheckpoint",
    conclude: "virtualConclude",
  });

  // ── E. reclaim: a real transactOwned() (1x1_owned) proof spending the ledger channel's full
  // held collateral note into a new held note for the virtual channel.
  const ledgerConcludeVp = {
    outcome: ledgerFinalOutcome,
    appData: "0x",
    turnNum: CONCLUDE_TURN,
    isFinal: true,
  };
  const virtualConcludeVp = {
    outcome: virtualFinalOutcome,
    appData: "0x",
    turnNum: CONCLUDE_TURN,
    isFinal: true,
  };
  const virtualStateHashValue = stateHash(virtualChannelId, virtualConcludeVp);

  const reclaimTargetRandomHex = freshRandomHex();

  await attempt("reclaim", async () => {
    const leaves = await scanAllLeaves(pool, poolIface, poseidon, deployBlock);
    const merkleRoot = BigInt(await pool.merkleRoot());
    const treeNumber = Number(await pool.treeNumber());
    const path = merklePath(poseidon, leaves, heldNotePosition);
    const reclaimBinding = ethers.keccak256(
      abiCoder.encode(
        ["bytes32", "bytes32", "uint256"],
        [ledgerChannelId, virtualChannelId, ledgerHeld],
      ),
    ) as `0x${string}`;
    const witness: BuildOwnedWitnessParams = {
      inputs: [
        {
          random: heldNoteRandom,
          value: ledgerHeld,
          position: heldNotePosition,
          merkleProofElements: path,
        },
      ],
      outputs: [
        {
          kind: "contractOwned",
          owner: adjudicatorAddr as `0x${string}`,
          random: toBig(reclaimTargetRandomHex),
          value: ledgerHeld,
        },
      ],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: ledgerHeld,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      adaptContract: adjudicatorAddr as `0x${string}`,
      adaptParams: reclaimBinding,
      ownerField: asOwnerField(BigInt(adjudicatorAddr)),
    };
    const prover = createSnarkjsProver();
    try {
      const handle = await proveOwnedTransaction({
        witness,
        artifacts: ownedArtifacts(),
        prover,
        poolAddress: poolSol as `0x${string}`,
      });
      const calldata = handle.toTransactCalldata();
      const decoded = poolIface.decodeFunctionData(
        "transactOwned",
        calldata.data,
      );
      const decodedTransactions = (decoded[0] as ethers.Result).toArray(true);
      const reclaimArgs = {
        sourceChannelId: ledgerChannelId,
        fixedPart: ledgerFixedPart,
        variablePart: ledgerConcludeVp,
        sourceOutcomeBytes: encodeOutcome(ledgerFinalOutcome),
        sourceAssetIndex: 0n,
        indexOfTargetInSource: 2n,
        targetStateHash: virtualStateHashValue,
        targetOutcomeBytes: encodeOutcome(virtualFinalOutcome),
        targetAssetIndex: 0n,
      };
      const newSourceOutcome = [
        {
          asset: usdcAddress,
          assetMetadata: { assetType: 0, metadata: "0x" },
          allocations: [
            {
              destination: aliceLedgerNpk,
              amount: ledgerHeld,
              allocationType: ALLOCATION_SIMPLE,
              metadata: "0x",
            },
            {
              destination: hubLedgerNpk,
              amount: 0n,
              allocationType: ALLOCATION_SIMPLE,
              metadata: "0x",
            },
          ],
        },
      ];
      const receipt = await callAndSend(
        adjudicator.connect(broadcaster) as typeof adjudicator,
        "reclaim",
        [
          reclaimArgs,
          encodeOutcome(newSourceOutcome),
          0n, // sourceRandom -- unused on-chain: newSourceHeld == 0 (full reclaim, no ledger remainder)
          toBig(reclaimTargetRandomHex),
          decodedTransactions,
        ],
      );
      const log = parseEvent(receipt, "Reclaimed");
      if (!log) throw new Error("reclaim: no Reclaimed event");
      const sourceHeldAfter: bigint = await adjudicator.heldValue(
        usdcAddress,
        ledgerChannelId,
      );
      const targetHeldAfter: bigint = await adjudicator.heldValue(
        usdcAddress,
        virtualChannelId,
      );
      if (sourceHeldAfter !== 0n || targetHeldAfter !== ledgerHeld)
        throw new Error(
          `post-reclaim held: ledger ${sourceHeldAfter} (expected 0), virtual ${targetHeldAfter} (expected ${ledgerHeld})`,
        );
      const transactOwnedLog = findPoolEvent(
        receipt,
        (e) => e.name === "TransactOwned",
      );
      if (!transactOwnedLog)
        throw new Error("reclaim: no TransactOwned event in the receipt");
      heldNotePosition = Number(transactOwnedLog.args.startPosition);
      return (
        `tx ${receipt.hash}; real 1x1_owned transactOwned() proof; AllocationType.GUARANTEE + ` +
        `GuaranteeMetadata{left,right}; ledger held ${ledgerHeld} -> 0, virtual held 0 -> ${ledgerHeld}`
      );
    } finally {
      await prover.close();
    }
  });

  // ── F. transfer: a real transactOwned() (1x1_owned) proof spending the virtual channel's held
  // note into a single AllocationType.SHIELD payout note (the other allocation is a zero-amount
  // placeholder, consuming no output slot) -- minting Alice's real settlement note.
  await attempt("transfer", async () => {
    const currentHolding = computeCommitment(
      poseidon,
      ownedNpk(adjudicatorAddr as `0x${string}`, toBig(reclaimTargetRandomHex)),
      usdcAddress,
      ledgerHeld,
    );
    const outcomeHash = ethers.keccak256(encodeOutcome(virtualFinalOutcome));
    const transferBinding = ethers.keccak256(
      abiCoder.encode(
        ["bytes32", "address", "bytes32", "bytes32", "bytes32"],
        [
          virtualChannelId,
          usdcAddress,
          ethers.toBeHex(currentHolding, 32),
          outcomeHash,
          virtualStateHashValue,
        ],
      ),
    ) as `0x${string}`;
    const leaves = await scanAllLeaves(pool, poolIface, poseidon, deployBlock);
    const merkleRoot = BigInt(await pool.merkleRoot());
    const treeNumber = Number(await pool.treeNumber());
    const path = merklePath(poseidon, leaves, heldNotePosition);
    const witness: BuildOwnedWitnessParams = {
      inputs: [
        {
          random: reclaimTargetRandomHex,
          value: ledgerHeld,
          position: heldNotePosition,
          merkleProofElements: path,
        },
      ],
      outputs: [
        {
          kind: "contractOwned",
          owner: asOwnerField(aliceKeyset.masterPublicKey),
          random: toBig(settlementRandomHex),
          value: ledgerHeld,
        },
      ],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: ledgerHeld,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      adaptContract: adjudicatorAddr as `0x${string}`,
      adaptParams: transferBinding,
      ownerField: asOwnerField(BigInt(adjudicatorAddr)),
    };
    const prover = createSnarkjsProver();
    try {
      const handle = await proveOwnedTransaction({
        witness,
        artifacts: ownedArtifacts(),
        prover,
        poolAddress: poolSol as `0x${string}`,
      });
      const calldata = handle.toTransactCalldata();
      const decoded = poolIface.decodeFunctionData(
        "transactOwned",
        calldata.data,
      );
      const decodedTransactions = (decoded[0] as ethers.Result).toArray(true);
      const receipt = await callAndSend(
        adjudicator.connect(broadcaster) as typeof adjudicator,
        "transfer",
        [
          0n, // assetIndex
          virtualChannelId,
          encodeOutcome(virtualFinalOutcome),
          virtualStateHashValue,
          [], // indices -- not supported, always empty
          0n, // remainderRandom -- unused: remainder == 0 (Alice's allocation absorbs the full surplus)
          decodedTransactions,
        ],
      );
      const log = parseEvent(receipt, "AllocationUpdated");
      if (!log) throw new Error("transfer: no AllocationUpdated event");
      const virtualHeldAfter: bigint = await adjudicator.heldValue(
        usdcAddress,
        virtualChannelId,
      );
      if (virtualHeldAfter !== 0n)
        throw new Error(
          `post-transfer virtual held ${virtualHeldAfter}, expected 0`,
        );
      return (
        `tx ${receipt.hash}; real 1x1_owned transactOwned() proof; AllocationType.SHIELD settlement ` +
        `minted a ${ledgerHeld}-value note for Alice (npk ${aliceSettlementNpk}); virtual held ${ledgerHeld} -> 0`
      );
    } finally {
      await prover.close();
    }
  });

  // ── G. scan + unshield: Alice reads PoolSol.preimageOf for the commitment her settlement
  // note's npk/value predict (a real on-chain check, not just local math), then unshields it
  // with a real plain transact() Groth16 proof (transactOwned() cannot unshield).
  let settlementPosition = -1;
  await attempt("scanSettlementNote", async () => {
    const expectedCommitment = computeCommitment(
      poseidon,
      toBig(aliceSettlementNpk.slice(2)),
      usdcAddress,
      ledgerHeld,
    );
    // pool.preimageOf's ABI type (PREIMAGE, built by poolInterface) is a bare, unnamed tuple
    // string -- same reason toPositionalShieldRequest exists for shield() -- so the return value
    // has no .npk/.value/.token named properties, only positional indices.
    const preimage = (await pool.preimageOf(
      ethers.toBeHex(expectedCommitment, 32),
    )) as ethers.Result;
    const preimageToken = preimage[1] as ethers.Result;
    if (
      BigInt(preimage[0] as string) !== toBig(aliceSettlementNpk.slice(2)) ||
      BigInt(preimage[2] as bigint) !== ledgerHeld ||
      (preimageToken[1] as string).toLowerCase() !== usdcAddress.toLowerCase()
    )
      throw new Error(
        `on-chain preimageOf(${ethers.toBeHex(expectedCommitment, 32)}) does not match the predicted settlement note`,
      );
    const leaves = await scanAllLeaves(pool, poolIface, poseidon, deployBlock);
    const position = leaves.findIndex((l) => l === expectedCommitment);
    if (position < 0)
      throw new Error(
        "scanSettlementNote: settlement commitment not found in the reconstructed tree",
      );
    settlementPosition = position;
    return (
      `real on-chain PoolSol.preimageOf confirms Alice's settlement note (npk ${aliceSettlementNpk}, ` +
      `value ${ledgerHeld}) at leaf ${position}`
    );
  });

  await attempt("unshield", async () => {
    const leaves = await scanAllLeaves(pool, poolIface, poseidon, deployBlock);
    const merkleRoot = BigInt(await pool.merkleRoot());
    const treeNumber = Number(await pool.treeNumber());
    const path = merklePath(poseidon, leaves, settlementPosition);
    const witness: BuildWitnessParams = {
      inputs: [
        {
          random: settlementRandomHex,
          value: ledgerHeld,
          position: settlementPosition,
          merkleProofElements: path,
        },
      ],
      outputs: [],
      tokenAddress: usdcAddress as `0x${string}`,
      sender: aliceSenderContext,
      signer: aliceSigner,
      summary: {
        tokenAddress: usdcAddress,
        inputTotal: ledgerHeld,
        outputs: [],
        changeValue: 0n,
      },
      merkleRoot,
      treeNumber,
      chainType: 0,
      chainId: 31337,
      unshield: 1,
      unshieldOutput: {
        recipient: alice.address as `0x${string}`,
        value: ledgerHeld,
      },
    };
    const prover = createSnarkjsProver();
    try {
      const handle = await prove({
        witness,
        artifacts: plainArtifacts(),
        prover,
        poolAddress: poolSol as `0x${string}`,
        unshieldPreimage: {
          npk: BigInt(alice.address),
          tokenType: 0,
          tokenAddress: usdcAddress as `0x${string}`,
          tokenSubID: 0n,
          value: ledgerHeld,
        },
      });
      const calldata = handle.toTransactCalldata();
      const balanceBefore: bigint = await usdc.balanceOf(alice.address);
      const receipt = await (
        await broadcaster.sendTransaction({
          to: calldata.to,
          data: calldata.data,
          value: calldata.value,
        })
      ).wait();
      if (!receipt || receipt.status !== 1)
        throw new Error("unshield: tx reverted");
      const balanceAfter: bigint = await usdc.balanceOf(alice.address);
      const delta = balanceAfter - balanceBefore;
      if (delta !== ledgerHeld)
        throw new Error(
          `alice's USDC balance delta ${delta}, expected ${ledgerHeld}`,
        );
      return (
        `tx ${receipt.hash}; real 1x1 plain transact() Groth16 proof unshields alice's settled note; ` +
        `her real USDC balance +${delta}`
      );
    } finally {
      await prover.close();
    }
  });

  if (verdicts.some((v) => !v.pass)) process.exitCode = 1;
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
