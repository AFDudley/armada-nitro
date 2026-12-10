// ABOUTME: Shared PoolSol ABI + depth-16 Poseidon Merkle tree helpers (root, sibling path, full-tree
// ABOUTME: leaf reconstruction) -- every gate script that drives PoolSol directly imports this instead
// ABOUTME: of keeping its own copy, so the tree math can never drift between armada-sol-scenario and
// ABOUTME: armada-charter-lifecycle.

import type { ethers as EthersNS } from "hardhat";

// PoolSol's Transaction (out/PoolSol.sol); Railgun's is the same without the last two fields of
// BoundParams (ownerField, publicOutputs).
export const PREIMAGE = "(bytes32,(uint8,address,uint256),uint120)";
export const CIPHERTEXT = "(bytes32[4],bytes32,bytes32,bytes,bytes)";
export const PROOF =
  "((uint256,uint256),(uint256[2],uint256[2]),(uint256,uint256))";
export const POOL_TXN = `(${PROOF},bytes32,bytes32[],bytes32[],(uint16,uint72,uint8,uint64,address,bytes32,${CIPHERTEXT}[],bytes32,${PREIMAGE}[]),${PREIMAGE})`;

// IArmadaPool's ShieldRequest (src/armada/IArmadaPool.sol): the preimage PREIMAGE already names,
// paired with a ShieldCiphertext (bytes32[3] encryptedBundle, bytes32 shieldKey) -- unvalidated
// on-chain (lib/armada-poc ShieldModule.sol's `_validateCommitmentPreimage` never reads it), so
// every gate sends zeroed ciphertext rather than a real ECIES-encrypted one.
export const SHIELD_CIPHERTEXT = "(bytes32[3],bytes32)";
export const SHIELD_REQUEST = `(${PREIMAGE},${SHIELD_CIPHERTEXT})`;

// ERC20 in Railgun/Armada's TokenType enum (src/armada/IArmadaPool.sol).
export const TOKEN_TYPE_ERC20 = 0;

export const TREE_DEPTH = 16;

// Railgun's zero value (armada-laconic labbook/2026-11-24-pool-for-nitro.md §2.1).
export const ZERO_VALUE = BigInt(
  "0x0488f89b25bc7011eaf6a5edce71aeafb9fe706faa3c0a5cd9cbe868ae3b9ffc",
);

/** circomlibjs ships no type declarations; this names the two members `treeRoot` calls. */
export interface PoseidonHasher {
  (inputs: bigint[]): unknown;
  F: { toString: (value: unknown) => string };
}

/**
 * PoolSol's real ABI (selectors independently confirmed against `forge inspect
 * env/armada-sol/PoolSol.sol:PoolSol methods`/`events` -- see env/gates/armada-sol/CLAUDE.md),
 * built from the raw Solidity source so its `error` declarations (needed to decode a revert)
 * never drift from the deployed contract. Every function/struct-tuple param here is UNNAMED
 * (regex-parsed from the source text, not forge's named-component JSON artifact), so a struct
 * argument must be passed as a positional array/tuple, never a named object -- see
 * `toPositionalShieldRequest` below for `shield`'s own `ShieldRequest`.
 */
export function poolInterface(
  ethers: typeof EthersNS,
  source: string,
): EthersNS.Interface {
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
    `function preimageOf(bytes32 commitment) view returns (${PREIMAGE})`,
    // lib/armada-poc/contracts/privacy-pool/interfaces/{IShieldModule,ITransactModule}.sol --
    // the exact events Charter's PoolSol is vendored to emit in place of today's `Shielded`.
    `event Shield(uint256 treeNumber, uint256 startPosition, ${PREIMAGE}[] commitments, ${SHIELD_CIPHERTEXT}[] shieldCiphertext, uint256[] fees)`,
    `event Transact(uint256 treeNumber, uint256 startPosition, bytes32[] hash, ${CIPHERTEXT}[] ciphertext)`,
    "event Nullified(uint16 treeNumber, bytes32[] nullifier)",
    "event Unshield(address to, (uint8,address,uint256) token, uint256 amount, uint256 fee)",
    "event TransactOwned(uint256 treeNumber, uint256 startPosition, bytes32[] hash)",
    "event PreimageRecorded(bytes32 commitment)",
    "event FeeRatioSet(uint128 num, uint128 den)",
    ...errors,
  ]);
}

/**
 * The root of a depth-16 incremental Merkle tree over `leaves`, in insertion order, with Poseidon
 * as the hash and Railgun's zero value padding every missing sibling (armada-laconic labbook
 * 2026-11-24-pool-for-nitro.md §2.1, §7 item P2). Independent of the pool's own `insertLeaf`.
 */
export function treeRoot(poseidon: PoseidonHasher, leaves: bigint[]): bigint {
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
 * missing sibling. Feeds @armada/sdk's `BuildOwnedWitnessParams.inputs[].merkleProofElements`/
 * `BuildWitnessParams.inputs[].merkleProofElements` (the owned and plain circuits' own path-
 * element witness input) for a note spend.
 */
export function merklePath(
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

/** PoolSol's `shield` ABI (built by `poolInterface()`) has unnamed tuple components, so ethers
 * refuses a named object for a struct argument ("cannot use object value with unnamed
 * components"); @armada/sdk's `buildShieldRequest()` returns exactly that named-object shape
 * (`ShieldRequest`: `{preimage: {npk, token: {...}, value}, ciphertext: {...}}`), built for a
 * typed contract wrapper, not for a raw-ABI call like this one. Converts it to the same
 * positional-array shape a hand-built `ShieldRequest` uses (PREIMAGE/SHIELD_CIPHERTEXT). */
export function toPositionalShieldRequest(shieldRequest: {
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
 * `transactOwned` call has landed (e.g. a prior run of a job against the same persisted
 * deployment, or another gate's own shields/spends), its own output commitments are ALSO leaves,
 * and a reconstruction that only scans `Shield` silently undercounts from that point on.
 * `Shield`'s own `commitments` are plaintext preimages (independently Poseidon-hashed here, same
 * formula PoolSol's own `hashPreimage` uses); `Transact`/`TransactOwned` emit the already-computed
 * commitment hash directly (`hash`), so those are used verbatim -- EXCEPT a `Transact` event's
 * trailing entry when `unshield != none`: `insertCommitments`'s loop bound is
 * `commitmentCiphertext.length`, not `commitments.length`, so the unshield preimage's own hash
 * (the `validateCiphertextCount`-mandated "+1" entry, checked in `validateUnshield` but never
 * `insertLeaf`-ed) is never a real leaf, even though the event still reports it in `hash` for
 * log completeness -- the event's own `ciphertext` array length is the real leaf count to slice
 * to. `TransactOwned` has no such asymmetry (`insertOwnedCommitments` inserts ALL of
 * `txn.commitments` unconditionally -- `transactOwned()` can't unshield). Each event's
 * `startPosition` places its (real) commitments at the exact leaf index rather than relying on
 * block/log-index ordering.
 */
export async function scanAllLeaves(
  pool: EthersNS.Contract,
  iface: EthersNS.Interface,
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
    (parsed!.args.commitments as EthersNS.Result[]).forEach((c, i) => {
      leaves[start + i] = BigInt(
        poseidon.F.toString(poseidon([BigInt(c[0]), BigInt(c[1][1]), c[2]])),
      );
    });
  }
  // PoolSol.insertCommitments only inserts the first `commitmentCiphertext.length` entries of
  // txn.commitments as real tree leaves (lib/armada-poc's own circuit convention): when
  // `unshield != none`, validateCiphertextCount requires EXACTLY ONE extra trailing commitment
  // beyond commitmentCiphertext.length -- the unshield preimage's own hash, checked in
  // validateUnshield for its hash binding, but NEVER inserted as a leaf (insertCommitments's loop
  // bound is commitmentCiphertext.length, not commitments.length). The Transact event's own
  // `ciphertext` array (txn.boundParams.commitmentCiphertext, PoolSol.applyTransaction's 4th
  // event arg) has exactly that length, so it -- not `hash.length` -- is the real leaf count for
  // a Transact event. TransactOwned has no such asymmetry: insertOwnedCommitments inserts ALL of
  // txn.commitments unconditionally (transactOwned() can't unshield), so every `hash` entry there
  // is a real leaf.
  const transactLogs = await pool.queryFilter(
    pool.filters.Transact(),
    deployBlock,
    "latest",
  );
  for (const log of transactLogs) {
    const parsed = iface.parseLog(log);
    const start = Number(parsed!.args.startPosition);
    const realLeafCount = (parsed!.args.ciphertext as EthersNS.Result[]).length;
    (parsed!.args.hash as string[]).slice(0, realLeafCount).forEach((h, i) => {
      leaves[start + i] = BigInt(h);
    });
  }
  const ownedLogs = await pool.queryFilter(
    pool.filters.TransactOwned(),
    deployBlock,
    "latest",
  );
  for (const log of ownedLogs) {
    const parsed = iface.parseLog(log);
    const start = Number(parsed!.args.startPosition);
    (parsed!.args.hash as string[]).forEach((h, i) => {
      leaves[start + i] = BigInt(h);
    });
  }

  if (leaves.some((l) => l === undefined))
    throw new Error(
      `scanAllLeaves: gap in the reconstructed ${total}-leaf tree (a leaf-inserting event this script doesn't scan?)`,
    );
  return leaves as bigint[];
}
