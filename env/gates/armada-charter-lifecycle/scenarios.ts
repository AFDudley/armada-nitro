// ABOUTME: Scenarios for HubCustodianSol's real FROST execute() and AdjudicatorSol/
// ABOUTME: ConsensusAppSol's real challenge -> checkpoint -> conclude lifecycle, on the fixturenet.

/**
 * Drives the Charter channel-authorization stack -- `HubCustodianSol.sol`, `AdjudicatorSol.sol`,
 * `ConsensusAppSol.sol` (env/armada-sol/) -- with real cryptography end to end, against the live
 * fixturenet (never Anvil, never a degenerate key):
 *
 * - `hubCustodianExecute`: a real 2-of-3 FROST threshold signature (`frost-signer sign --format
 *   json`, this image's own binary, over two of the three key-share files the
 *   `armada-frost-keygen` job wrote) authorizes `HubCustodianSol.execute`, which calls the
 *   custodian's own `rotateGroupKey` (`onlySelf`) back to its current key -- a genuine
 *   state-changing, FROST-gated call, not a view.
 * - `challenge` / `checkpoint` / `conclude`: a 2-party `[aliceEOA, hubCustodianSol]` channel,
 *   `appDefinition = ConsensusAppSol` (the REAL contract, not a mock), carried through all three
 *   ForceMove transitions with a real unanimous candidate at every step -- Alice's real
 *   secp256k1 ECDSA signature recovers through `ecrecover`; the hub's real FROST signature is
 *   checked live through `HubCustodianSol.isValidSignature` -> `FROSTExternal.verifySignature`
 *   -> the EIP-1271 magic value, exactly as `test/AdjudicatorSol.t.sol`'s own
 *   `test_challenge_checkpoint_conclude_viaRealConsensusAppSol` exercises it (that Foundry test
 *   is this script's live-fixturenet counterpart; its `_channelId`/`_stateHash`/`_aliceSig`/
 *   `_hubSig` formulas are reproduced here against the real network instead of a local EVM).
 *
 * The channel's outcome is deliberately empty (no asset moves): depositFromNote's real path
 * needs a plain `transact` Groth16 proof whose output commitment's npk is forced to
 * `AdjudicatorSol.ownedNpk(depositRandom)`, and `@armada/sdk`'s plain-transact witness builder
 * has no public API to set an arbitrary output npk (every output note goes through
 * `createTransferNote`, which always derives npk from a real wallet's `masterPublicKey`) --
 * an honest, separately reported gap, not faked here. See env/gates/armada-sol/scenarios.ts for
 * the real-proof `transact`/`transactOwned` coverage this complements.
 *
 * Prints one line `VERDICT <name> PASS|FAIL <detail>` per scenario, and exits non-zero on any
 * FAIL.
 */

import { ethers } from "hardhat";
import * as fs from "fs";
import { execFileSync } from "node:child_process";
import { loadAdjudicatorAbi } from "./adjudicator-abi";

const MANIFEST_PATH = process.env.MANIFEST_PATH || "/env/manifest.json";
const FORGE_OUT_DIR = process.env.FORGE_OUT_DIR || "/src/armada-nitro/out";
const FROST_SHARE_DIR = process.env.FROST_SHARE_DIR || "/env";
const FROST_SIGNER = process.env.FROST_SIGNER || "frost-signer";
const CHALLENGE_DURATION = 1000n; // seconds; long enough that checkpoint never races past it

const abiCoder = ethers.AbiCoder.defaultAbiCoder();

const verdicts: { fn: string; pass: boolean; detail: string }[] = [];
function recordVerdict(v: { fn: string; pass: boolean; detail: string }) {
  verdicts.push(v);
  console.log(`VERDICT ${v.fn} ${v.pass ? "PASS" : "FAIL"} ${v.detail}`);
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

/** AdjudicatorSol.sol's own `stateHashOf`: keccak256(abi.encode(channelId, appData, outcome,
 * turnNum, isFinal)). `outcome` is always empty here, so its exact element type does not affect
 * the encoded bytes, but it is spelled out in full to match AdjudicatorSol's real
 * SingleAssetExit/AssetMetadata/Allocation shape. */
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
    [
      "bytes32",
      "bytes",
      "tuple(address asset, tuple(uint8 assetType, bytes metadata) assetMetadata, tuple(bytes32 destination, uint256 amount, uint8 allocationType, bytes metadata)[] allocations)[]",
      "uint48",
      "bool",
    ],
    [channelId, vp.appData, vp.outcome, vp.turnNum, vp.isFinal],
  );
  return ethers.keccak256(encoded);
}

async function main() {
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, "utf-8"));
  const hubCustodianAddr: string = manifest.charterHubCustodian.hubCustodianSol;
  const groupKeyX: bigint = BigInt(manifest.charterHubCustodian.groupKeyX);
  const groupKeyY: bigint = BigInt(manifest.charterHubCustodian.groupKeyY);
  const consensusAppAddr: string = manifest.charterConsensusApp.consensusAppSol;
  const adjudicatorAddr: string = manifest.charterAdjudicatorSol.adjudicatorSol;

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

  const signers = await ethers.getSigners();
  const byAddress = (a: string) => {
    const s = signers.find((x) => x.address.toLowerCase() === a.toLowerCase());
    if (!s) throw new Error(`${a} is not among the hub network's signers`);
    return s;
  };
  // Any funded account may broadcast execute/challenge/checkpoint/conclude (ForceMove never
  // requires the sender to be a participant, only the embedded signatures); the payer account
  // armada-sol-scenario already uses is already funded for gas.
  const broadcaster = byAddress(manifest.testAccounts[0].address);

  // 0. HubCustodianSol.execute(): a real FROST-authorized call, round-tripping the SAME group
  // key through rotateGroupKey (onlySelf) -- a genuine state-changing call with a real 2-of-3
  // threshold signature, not a no-op view.
  {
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
    const sig = frostSign(opHash);
    const receipt = await (
      await broadcaster.sendTransaction({
        to: hubCustodianAddr,
        data: hubCustodian.interface.encodeFunctionData("execute", [
          hubCustodianAddr,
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
    const nonceAfter: bigint = await hubCustodian.nonce();
    const xAfter: bigint = await hubCustodian.groupKeyX();
    const yAfter: bigint = await hubCustodian.groupKeyY();
    const pass =
      receipt!.status === 1 &&
      nonceAfter === nonceBefore + 1n &&
      xAfter === groupKeyX &&
      yAfter === groupKeyY;
    recordVerdict({
      fn: "hubCustodianExecute",
      pass,
      detail:
        `tx ${receipt!.hash}; real 2-of-3 FROST signature over operationHash ${opHash}; ` +
        `nonce ${nonceBefore} -> ${nonceAfter}; rotateGroupKey (same key) executed via execute()`,
    });
  }

  // 1-3. challenge -> checkpoint -> conclude: an empty-outcome [aliceEOA, hubCustodianSol]
  // channel against the REAL ConsensusAppSol, authorized unanimously at every step.
  const alice = ethers.Wallet.createRandom();
  const fixedPart = {
    participants: [alice.address, hubCustodianAddr],
    channelNonce: BigInt(Date.now()),
    appDefinition: consensusAppAddr,
    challengeDuration: CHALLENGE_DURATION,
  };
  const channelId: string = await adjudicator.getChannelId(fixedPart);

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
  const variablePart = (turnNum: bigint, isFinal: boolean) => ({
    outcome: [] as unknown[],
    appData: "0x",
    turnNum,
    isFinal,
  });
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

  // challenge: turnNum 1, unanimous, empty proof -- ConsensusAppSol.stateIsSupported requires
  // proof.length == 0 and candidate.signedBy == the full participant mask.
  {
    const vp = variablePart(1n, false);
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
    recordVerdict({
      fn: "challenge",
      pass:
        !!receipt &&
        receipt.status === 1 &&
        !!log &&
        log.args.channelId === channelId,
      detail: `tx ${receipt!.hash}; channelId ${channelId}; ChallengeRegistered finalizesAt ${log?.args.finalizesAt}`,
    });
  }

  // checkpoint: turnNum 2, unanimous, empty proof -- clears the outstanding challenge.
  {
    const vp = variablePart(2n, false);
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
    recordVerdict({
      fn: "checkpoint",
      pass:
        !!receipt && receipt.status === 1 && !!log && log.args[0] === channelId,
      detail: `tx ${receipt!.hash}; ChallengeCleared turnNum ${log?.args[1]}`,
    });
  }

  // conclude: a final state, unanimous -- never calls appDefinition, but exercised on the SAME
  // real-ConsensusAppSol channel to close the full challenge/checkpoint/conclude lifecycle
  // against it end to end.
  {
    const vp = variablePart(3n, true);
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
    recordVerdict({
      fn: "conclude",
      pass:
        !!receipt && receipt.status === 1 && !!log && log.args[0] === channelId,
      detail: `tx ${receipt!.hash}; Concluded at ${log?.args[1]}`,
    });
  }

  if (verdicts.some((v) => !v.pass)) process.exitCode = 1;
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
