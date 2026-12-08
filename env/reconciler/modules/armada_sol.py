"""armada_sol module: deploy PoolSol, the pool contract that armada-laconic-mono's armada-sol emits
from its Lean declaration (`armada-sol/ArmadaSol/PoolContract.lean`), next to Armada's own pool.

The source is vendored at env/armada-sol/PoolSol.sol, because the monorepo is private and the
image clones sources anonymously. env/armada-sol/provenance.json records the monorepo commit, the
source's SHA-256, the solc profile, and the SHA-256 of the runtime bytecode that the Lean bytecode
statements are about (`ArmadaSol/Bytecode/Pool/Code.lean`), with the link and immutable offsets.
See env/armada-sol/README.md.

The constructor takes no keys (armada-laconic-mono 8d136e70, `evm-a58a`): it only sets the fee
admin, the treasury, the maximum batch and the initial fee ratio, and writes the empty-tree root.
After the deploy, the fee admin registers each shape's verifying key with `registerKey` (plain) or
`registerOwnedKey` (owned), then calls `seal()`. `shield`, `transact` and `transactOwned` revert
with `notSealed` until `seal()` runs; `registerKey`/`registerOwnedKey`/`seal` revert with
`alreadySealed` once it has.

apply() compiles the source with solc 0.8.31 under the recorded profile, links the PoseidonT3 and
PoseidonT4 contracts that the armada module records (Armada's own deploy creates them), deploys
with the target's initial fee ratio, then registers the verifying keys of Armada's circuit build
(/src/armada-circuits/build/<n>x<m>/vkey.json) for the shapes that Armada's deploy registers, and
seals. The circuit release has no owned circuit, so no `registerOwnedKey` call is made.

apply() redeploys when the recorded `monorepoCommit` differs from provenance.json's: a deployed pool
of a different version is not a match, so apply() deploys the current version and replaces the
manifest entry. Each step after the deploy is idempotent: a key whose storage already holds a
nonzero `alpha1.x` is read as already registered and skipped; a pool whose storage already reads
`poolSealed = true` is read as already sealed, and no registration or `seal()` call is made (every
registration call reverts `alreadySealed` once sealed, so there is nothing left to do). A fresh
deploy, registration and seal in the same run reports action "deployed"; finishing registration or
sealing an existing, unsealed pool reports "configured"; an existing, already-sealed pool reports
"present" and sends no transaction.

verify() checks three things, two of them oracles from outside the code under test:
- the deployed runtime, with the link and immutable bytes set to zero, has the SHA-256 that the
  provenance records from the Lean statement; the link bytes are the recorded Poseidon addresses;
  the immutable bytes are the fee admin and the maximum batch;
- the pool is sealed (storage reads `poolSealed = true`);
- for each shape, the key in storage (read by solc's storage layout) is equal to the key that the
  demo3 pool on Sepolia returns from `getVerificationKey`; a missing or zero key cannot equal
  Sepolia's nonzero one, so this also proves the key is present.

---- Charter cutover prep (not active in this repository state) --------------------------------

armada-charter's `contract` command (the same pipeline that emits PoolSol.sol) is moving to two
more changes this module is written ahead of:

- PoolSol's verification-key registry becomes its own vendored contract, Groth16Verifier.sol,
  whose address PoolSol's constructor takes as its new first argument. `registerKey`,
  `registerOwnedKey`, `seal` and `getVerificationKey` move there unchanged -- direct external
  calls, no router/fallback selector dispatch (the same plain calls PoolSol itself takes today) --
  plus a new `isSealed()` getter so this module never needs to assume the verifier's storage
  layout. `_groth16_provenance()`/`_deploy_groth16_verifier()` compile and deploy it with the same
  solc-standard-json + provenance machinery `_compile_source()`/`_check_runtime()` already use for
  PoolSol, generalized so both share it.
- a Charter HubCustodianSol is vendored the same way, FROST-only (operator ruling 2026-12-07: no
  delegate ECDSA keys, no `revocationDelay` -- its constructor takes only the FROST group key).
  It links against FROSTExternal (src/FROSTExternal.sol, this repository's own code, built with
  `forge build`, never vendored) instead of inlining frost-secp256k1-evm/FROST.sol the way
  src/HubCustodian.sol does. `_deploy_charter_hub_custodian()` deploys FROSTExternal fresh, then
  HubCustodianSol.sol linked against it. This half has landed: env/armada-sol/HubCustodianSol.sol
  and hub-custodian-sol-provenance.json are the REAL Charter-emitted, Blanc-verified contract
  (armada-laconic-mono @ 41e48d1fc1 -- see env/armada-sol/README.md), and the custodian branch
  below runs for real once a target sets `charterHubCustodianGroupKeyFile`.
- a Charter AdjudicatorSol is vendored the same way: env/armada-sol/AdjudicatorSol.sol and
  adjudicator-sol-provenance.json are the REAL Charter-emitted, note-native channel adjudicator
  (armada-laconic-mono @ d10e063492 -- see env/armada-sol/README.md). It declares no external
  library (no `links` entry) and its only immutable is the pool address (`immutables.pool`).
  Unlike HubCustodianSol it has no Blanc bytecode certificate yet (no `statement` field); its
  provenance's `runtimeSha256` is independently reproduced by compiling with the recorded solc
  profile. `_deploy_charter_adjudicator()` deploys it directly (no linking) against the pool
  armadaSol itself deployed/observed and a target's `charterAdjudicatorAssets` list, in the same
  `charterHubCustodianGroupKeyFile`-gated branch as the custodian above.

The Groth16Verifier.sol half above is still gated on that source file's presence
(env/armada-sol/Groth16Verifier.sol) -- it is not vendored yet, so PoolSol's constructor keeps
taking the plain (no-verifier) argument list and `apply()`/`verify()` behave exactly as the plain
docstring above describes for that half, with no new manifest key and no new transaction.
"""

from __future__ import annotations

from typing import Any

import hashlib
import json
import subprocess
from pathlib import Path

from reconciler.context import CastError, Context, resolve_target_mode, to_int
from reconciler.modules import _wallet
from reconciler.modules._circuits import CIRCUITS_BUILD_DIR
from reconciler.modules.armada import _SEPOLIA_POOL, _TESTING_ARTIFACT_CONFIGS

_SOURCE_DIR = Path(__file__).resolve().parents[2] / "armada-sol"
_SOURCE = _SOURCE_DIR / "PoolSol.sol"
_PROVENANCE = _SOURCE_DIR / "provenance.json"

# The svm-rs path where the image's solc stage puts solc 0.8.31
# (stack/container-build/cerc-armada-nitro-env/Dockerfile, stage `solc-pool`).
_SOLC = Path("/root/.svm/0.8.31/solc-0.8.31")

# The treasury is Armada's (armada.py `_TREASURY_ACCOUNT_INDEX`); the fee admin is an account that
# no other module uses, so a scenario can call `setFeeRatio`, `registerKey` and `seal` with a known
# key.
_TREASURY_ACCOUNT_INDEX = 7
_FEE_ADMIN_ACCOUNT_INDEX = 8

# The constructor takes no keys (8d136e70): only the fee admin, the treasury, the maximum batch
# and the initial fee ratio.
_CONSTRUCTOR_SIG = "constructor(address,address,uint256,uint128,uint128)"

# `ShapedKey` is (nullifiers, commitments, VerifyingKey), and `VerifyingKey` is
# (artifactsIPFSHash, alpha1, beta2, gamma2, delta2, ic) (out/PoolSol.sol).
_VK_TYPE = "(string,(uint256,uint256),(uint256[2],uint256[2]),(uint256[2],uint256[2]),(uint256[2],uint256[2]),(uint256,uint256)[])"
_REGISTER_KEY_SIG = f"registerKey((uint256,uint256,{_VK_TYPE}))"
_REGISTER_OWNED_KEY_SIG = f"registerOwnedKey((uint256,uint256,{_VK_TYPE}))"
_SEAL_SIG = "seal()"
_GET_VERIFICATION_KEY_SIG = "getVerificationKey(uint256,uint256)"

# solc's storage layout of PoolSol: `verificationKeys` is the mapping at slot 24,
# `ownedVerificationKeys` at slot 25, `poolSealed` at slot 26 (a lone `bool`, so nonzero means
# true). A `VerifyingKey` takes the string at +0, ten words at +1..+14 and the `ic` array at +15
# (armada-sol/ArmadaSol/Bytecode/Pool/Decode.lean, the same table).
_VERIFICATION_KEYS_SLOT = 24
_OWNED_VERIFICATION_KEYS_SLOT = 25
_POOL_SEALED_SLOT = 26
_WORD = 1 << 256

# ---- Charter cutover prep: see the module docstring's last section. The Groth16Verifier.sol
# half below is dead code until env/armada-sol/Groth16Verifier.sol is vendored; the
# HubCustodianSol.sol half (from _HUB_CUSTODIAN_SOL_SOURCE on) is real -- that file and its
# provenance are vendored. ----

_GROTH16_SOURCE = _SOURCE_DIR / "Groth16Verifier.sol"
_GROTH16_PROVENANCE = _SOURCE_DIR / "groth16-verifier-provenance.json"
_GROTH16_CONTRACT_NAME = "Groth16Verifier"
_IS_SEALED_SIG = "isSealed()(bool)"
# Groth16Verifier's registry needs the same admin gate PoolSol's own `registerKey`/`seal` have
# today (`_send_as(ctx, fee_admin_key, ...)`), so its constructor takes the fee admin directly,
# the same way PoolSol's own does.
_GROTH16_CONSTRUCTOR_SIG = "constructor(address)"
# Charter's PoolSol constructor gains the verifier's address as its new first argument, ahead of
# the fee admin, treasury, maximum batch and initial fee ratio `_CONSTRUCTOR_SIG` already names.
_CHARTER_CONSTRUCTOR_SIG = "constructor(address,address,address,uint256,uint128,uint128)"

# armada-nitro root (env/reconciler/modules/armada_sol.py -> repo root), to find FROSTExternal's
# `forge build` artifact -- the same resolution armada_nitro.py's _ARMADA_NITRO_ROOT uses.
_ARMADA_NITRO_ROOT = Path(__file__).resolve().parents[3]
_FROST_EXTERNAL_ARTIFACT = _ARMADA_NITRO_ROOT / "out" / "FROSTExternal.sol" / "FROST.json"

_HUB_CUSTODIAN_SOL_SOURCE = _SOURCE_DIR / "HubCustodianSol.sol"
_HUB_CUSTODIAN_SOL_PROVENANCE = _SOURCE_DIR / "hub-custodian-sol-provenance.json"
_HUB_CUSTODIAN_SOL_CONTRACT_NAME = "HubCustodianSol"
# FROST-only (operator ruling 2026-12-07): no delegates, no revocationDelay.
_HUB_CUSTODIAN_SOL_CONSTRUCTOR_SIG = "constructor(uint256,uint256)"

_ADJUDICATOR_SOL_SOURCE = _SOURCE_DIR / "AdjudicatorSol.sol"
_ADJUDICATOR_SOL_PROVENANCE = _SOURCE_DIR / "adjudicator-sol-provenance.json"
_ADJUDICATOR_SOL_CONTRACT_NAME = "AdjudicatorSol"
# (address poolAddr_, address[] memory assets0): no delegate keys, no FROST -- this contract
# never touches participant authorization types, only the pool it reads notes from.
_ADJUDICATOR_SOL_CONSTRUCTOR_SIG = "constructor(address,address[])"


def _provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_PROVENANCE.read_text())
    actual = hashlib.sha256(_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(f"{_SOURCE} sha256 = {actual}, provenance.json records {prov['sourceSha256']}")
    return prov


def _compile_source(
    source: Path, contract_name: str, profile: dict[str, Any], *, solc: Path = _SOLC
) -> dict[str, Any]:
    """solc's creation bytecode and its link references for `contract_name`, the sole contract
    in the flattened single-file source at `source`, compiled under `profile` (a provenance
    record's `solc` field: `viaIR`, `optimizerRuns`, `evmVersion`). Shared by every Charter-
    emitted contract this module deploys (PoolSol, HubCustodianSol.sol, and -- once vendored --
    Groth16Verifier.sol), since armada-charter's `contract` command emits all of them the same
    way: one flattened file, no imports, with foreign libraries linked by name afterward."""
    filename = source.name
    request = {
        "language": "Solidity",
        "sources": {filename: {"content": source.read_text()}},
        "settings": {
            "viaIR": profile["viaIR"],
            "optimizer": {"enabled": True, "runs": profile["optimizerRuns"]},
            "evmVersion": profile["evmVersion"],
            "outputSelection": {
                filename: {contract_name: ["evm.bytecode.object", "evm.bytecode.linkReferences"]}
            },
        },
    }
    result = subprocess.run(
        [str(solc), "--standard-json"], input=json.dumps(request), capture_output=True, text=True
    )
    if result.returncode != 0:
        raise CastError(f"solc failed (exit {result.returncode}): {result.stderr.strip()}")
    output = json.loads(result.stdout)
    errors = [e["formattedMessage"] for e in output.get("errors", []) if e["severity"] == "error"]
    if errors:
        raise CastError("solc errors: " + "; ".join(errors))
    return dict(output["contracts"][filename][contract_name]["evm"]["bytecode"])


def _link(bytecode: dict[str, Any], addresses: dict[str, str]) -> str:
    code: str = bytecode["object"]
    for libs in bytecode["linkReferences"].values():
        for lib, refs in libs.items():
            address = addresses[lib].lower().removeprefix("0x")
            for ref in refs:
                start = 2 * ref["start"]
                code = code[:start] + address + code[start + 40 :]
    return code


def _vk_value(n: int, m: int) -> str:
    """The key of shape (n, m) as a `cast abi-encode` tuple, formatted as Armada's
    `formatVKeyForSolidity` (lib/artifacts.ts) formats it: G2 coordinates swapped, and the
    `QmPOC_<n>x<m>` artifacts hash."""
    vk = json.loads((CIRCUITS_BUILD_DIR / f"{n}x{m}" / "vkey.json").read_text())

    def g1(p: list[str]) -> str:
        return f"({p[0]},{p[1]})"

    def g2(p: list[list[str]]) -> str:
        return f"([{p[0][1]},{p[0][0]}],[{p[1][1]},{p[1][0]}])"

    ic = ",".join(g1(p) for p in vk["IC"])
    return (
        f"(QmPOC_{n}x{m},{g1(vk['vk_alpha_1'])},{g2(vk['vk_beta_2'])},{g2(vk['vk_gamma_2'])},"
        f"{g2(vk['vk_delta_2'])},[{ic}])"
    )


def observe(ctx: Context) -> dict[str, Any] | None:
    return ctx.manifest.get("armadaSol")


def _zero_verification_key_encoded(ctx: Context) -> str:
    """The ABI encoding `getVerificationKey` returns for an unset shape: every field zero. Pure
    ABI encoding, independent of any contract's storage layout, so it is the "not registered yet"
    sentinel for a verifier contract reached only through calls (Groth16Verifier.sol)."""
    zero_value = '("",(0,0),([0,0],[0,0]),([0,0],[0,0]),([0,0],[0,0]),[])'
    return ctx._run(["cast", "abi-encode", f"f({_VK_TYPE})", zero_value])


def _deploy_groth16_verifier(ctx: Context, fee_admin: str) -> tuple[str, int]:
    """Deploys Groth16Verifier.sol fresh and returns (address, gasUsed)."""
    prov = _groth16_provenance()
    code = _link(_compile_source(_GROTH16_SOURCE, _GROTH16_CONTRACT_NAME, prov["solc"]), {})
    args = ctx._run(["cast", "abi-encode", _GROTH16_CONSTRUCTOR_SIG, fee_admin])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"Groth16Verifier deploy reverted: tx {receipt['transactionHash']}")
    return receipt["contractAddress"], to_int(receipt["gasUsed"])


def apply(ctx: Context, observed: dict[str, Any] | None) -> tuple[str, int]:
    mode, params = resolve_target_mode(ctx.target["armada_sol"])
    if mode != "deploy":
        raise ctx.fail("armada_sol supports only deploy")
    prov = _provenance()

    gas_total = 0
    deployed_now = False
    if observed and observed.get("pool") and observed.get("monorepoCommit") == prov["monorepoCommit"]:
        sol = dict(observed)
    else:
        armada = ctx.manifest.get("armada")
        if not armada or not armada.get("poseidonT3") or not armada.get("poseidonT4"):
            raise ctx.fail(
                "armada has not recorded its Poseidon contracts; run it before armada_sol (MODULE_ORDER)"
            )

        code = _link(
            _compile_source(_SOURCE, "PoolSol", prov["solc"]),
            {"PoseidonT3": armada["poseidonT3"], "PoseidonT4": armada["poseidonT4"]},
        )
        fee_admin = _wallet.address(_FEE_ADMIN_ACCOUNT_INDEX)
        treasury = _wallet.address(_TREASURY_ACCOUNT_INDEX)
        max_batch = int(params["maxBatch"])
        fee_num = int(params["feeNum"])
        fee_den = int(params["feeDen"])

        # Charter cutover prep: see the module docstring. `None` until Groth16Verifier.sol is
        # vendored -- every run until then takes the plain-constructor branch below unchanged.
        groth16_verifier: str | None = None
        if _GROTH16_SOURCE.exists() and _GROTH16_PROVENANCE.exists():
            groth16_verifier, verifier_gas = _deploy_groth16_verifier(ctx, fee_admin)
            gas_total += verifier_gas

        if groth16_verifier:
            args = ctx._run(
                [
                    "cast",
                    "abi-encode",
                    _CHARTER_CONSTRUCTOR_SIG,
                    groth16_verifier,
                    fee_admin,
                    treasury,
                    str(max_batch),
                    str(fee_num),
                    str(fee_den),
                ]
            )
        else:
            args = ctx._run(
                [
                    "cast",
                    "abi-encode",
                    _CONSTRUCTOR_SIG,
                    fee_admin,
                    treasury,
                    str(max_batch),
                    str(fee_num),
                    str(fee_den),
                ]
            )

        receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
        if to_int(receipt["status"]) != 1:
            raise ctx.fail(f"PoolSol deploy reverted: tx {receipt['transactionHash']}")
        gas_total += to_int(receipt["gasUsed"])
        sol = {
            "pool": receipt["contractAddress"],
            "deployBlock": to_int(receipt["blockNumber"]),
            "feeAdmin": fee_admin,
            "treasury": treasury,
            "maxBatch": max_batch,
            "poseidonT3": armada["poseidonT3"],
            "poseidonT4": armada["poseidonT4"],
            "monorepoCommit": prov["monorepoCommit"],
        }
        if groth16_verifier:
            sol["groth16Verifier"] = groth16_verifier
        deployed_now = True

    pool = sol["pool"]
    verifier = sol.get("groth16Verifier")
    registrar = verifier or pool
    fee_admin_key = _wallet.private_key(_FEE_ADMIN_ACCOUNT_INDEX)
    if verifier:
        sealed = ctx.cast("call", verifier, _IS_SEALED_SIG) == "true"
    else:
        sealed = _storage(ctx, pool, _POOL_SEALED_SLOT) != 0
    registered_now = False
    if not sealed:
        zero_vk = _zero_verification_key_encoded(ctx) if verifier else None
        for n, m in _TESTING_ARTIFACT_CONFIGS:
            if verifier:
                stored = ctx.cast("call", verifier, _GET_VERIFICATION_KEY_SIG, str(n), str(m))
                already_registered = stored.lower() != zero_vk.lower()  # type: ignore[union-attr]
            else:
                already_registered = _key_registered(ctx, pool, _VERIFICATION_KEYS_SLOT, n, m)
            if already_registered:
                continue
            value = f"({n},{m},{_vk_value(n, m)})"
            receipt = _send_as(ctx, fee_admin_key, registrar, _REGISTER_KEY_SIG, value)
            if to_int(receipt["status"]) != 1:
                raise ctx.fail(f"registerKey({n},{m}) reverted: tx {receipt['transactionHash']}")
            gas_total += to_int(receipt["gasUsed"])
            registered_now = True
        # The circuit release has no owned circuit (armada.py's _TESTING_ARTIFACT_CONFIGS has no
        # owned shapes), so no registerOwnedKey call is made here; an owned shape would register
        # the same way, against _OWNED_VERIFICATION_KEYS_SLOT and _REGISTER_OWNED_KEY_SIG (or, on
        # the verifier, the same `getVerificationKey`/zero-sentinel check and a direct call).
        receipt = _send_as(ctx, fee_admin_key, registrar, _SEAL_SIG)
        if to_int(receipt["status"]) != 1:
            raise ctx.fail(f"seal() reverted: tx {receipt['transactionHash']}")
        gas_total += to_int(receipt["gasUsed"])
        registered_now = True

    ctx.manifest["armadaSol"] = sol

    # Charter cutover prep: see the module docstring. env/armada-sol/HubCustodianSol.sol and
    # AdjudicatorSol.sol are vendored now, so both branches are live; `charterHubCustodianGroupKeyFile`
    # is not in any committed target today, so this stays a no-op until a target sets that parameter.
    charter_action = None
    if _HUB_CUSTODIAN_SOL_SOURCE.exists() and _HUB_CUSTODIAN_SOL_PROVENANCE.exists():
        group_key_file = params.get("charterHubCustodianGroupKeyFile")
        if group_key_file:
            hub_prov = _hub_custodian_sol_provenance()
            charter_observed = ctx.manifest.get("charterHubCustodian")
            if charter_observed and charter_observed.get("monorepoCommit") == hub_prov["monorepoCommit"]:
                ctx.manifest["charterHubCustodian"] = dict(charter_observed)
            else:
                charter, charter_gas = _deploy_charter_hub_custodian(ctx, params, hub_prov)
                charter["monorepoCommit"] = hub_prov["monorepoCommit"]
                ctx.manifest["charterHubCustodian"] = charter
                gas_total += charter_gas
                charter_action = "deployed"

            # Charter cutover prep, continued: once the custodian above exists, the note-native
            # channel adjudicator deploys against the SAME pool armadaSol itself just
            # deployed/observed (`pool`, above), configured with the target's asset list. No
            # library to link (AdjudicatorSol.sol declares none).
            if _ADJUDICATOR_SOL_SOURCE.exists() and _ADJUDICATOR_SOL_PROVENANCE.exists():
                adj_prov = _adjudicator_sol_provenance()
                assets = list(params.get("charterAdjudicatorAssets", []))
                adj_observed = ctx.manifest.get("charterAdjudicatorSol")
                if (
                    adj_observed
                    and adj_observed.get("monorepoCommit") == adj_prov["monorepoCommit"]
                    and adj_observed.get("pool") == pool
                    and adj_observed.get("assets") == assets
                ):
                    ctx.manifest["charterAdjudicatorSol"] = dict(adj_observed)
                else:
                    adjudicator, adjudicator_gas = _deploy_charter_adjudicator(ctx, pool, assets, adj_prov)
                    adjudicator["monorepoCommit"] = adj_prov["monorepoCommit"]
                    ctx.manifest["charterAdjudicatorSol"] = adjudicator
                    gas_total += adjudicator_gas
                    charter_action = "deployed"

    ctx.manifest.setdefault("gasUsed", {})
    ctx.manifest["gasUsed"]["armada_sol"] = ctx.manifest["gasUsed"].get("armada_sol", 0) + gas_total
    if deployed_now or charter_action == "deployed":
        return "deployed", gas_total
    if registered_now:
        return "configured", gas_total
    return "present", gas_total


def _word(n: int) -> str:
    return "0x" + format(n % _WORD, "064x")


def _storage(ctx: Context, pool: str, slot: int) -> int:
    return int(ctx.cast("storage", pool, _word(slot)), 16)


def _key_base(ctx: Context, slot: int, n: int, m: int) -> int:
    """The storage slot of the `VerifyingKey` at `slot[n][m]` (`verificationKeys` or
    `ownedVerificationKeys`). `cast index` is offline and takes no --rpc-url, so it runs
    through `_run`."""
    outer = ctx._run(["cast", "index", "uint256", str(n), str(slot)])
    return int(ctx._run(["cast", "index", "uint256", str(m), outer]), 16)


def _key_registered(ctx: Context, pool: str, slot: int, n: int, m: int) -> bool:
    """A key is registered once its `alpha1.x` word (the `VerifyingKey` struct's +1 offset) is
    nonzero; `registerKey`/`registerOwnedKey` read the same word to refuse a second write
    (`keyAlreadySet`)."""
    return _storage(ctx, pool, _key_base(ctx, slot, n, m) + 1) != 0


def _send_as(ctx: Context, private_key: str, *args: str) -> dict[str, Any]:
    """Sign and publish a transaction with an arbitrary private key, for the calls only PoolSol's
    fee admin may make (`registerKey`, `registerOwnedKey`, `seal`). Mirrors `Context.send`,
    substituting the key."""
    out = ctx._run(["cast", "send", "--private-key", private_key, "--json", "--rpc-url", ctx.rpc_url, *args])
    result: dict[str, Any] = json.loads(out)
    return result


def _stored_vk(ctx: Context, pool: str, n: int, m: int) -> str:
    """The key of shape (n, m) read from storage, ABI-encoded as `getVerificationKey` returns it."""
    base = _key_base(ctx, _VERIFICATION_KEYS_SLOT, n, m)
    head = _storage(ctx, pool, base)
    if head & 1:
        raise ctx.fail(
            f"artifactsIPFSHash of shape ({n},{m}) is a long string; the check reads only short ones"
        )
    text = head.to_bytes(32, "big")[: (head & 0xFF) // 2].decode()
    w = [_storage(ctx, pool, base + i) for i in range(1, 15)]
    ic_len = _storage(ctx, pool, base + 15)
    ic_base = int(ctx._run(["cast", "keccak", _word(base + 15)]), 16)
    ic = [
        (_storage(ctx, pool, ic_base + 2 * i), _storage(ctx, pool, ic_base + 2 * i + 1))
        for i in range(ic_len)
    ]
    value = (
        f"({text},({w[0]},{w[1]}),([{w[2]},{w[3]}],[{w[4]},{w[5]}]),([{w[6]},{w[7]}],[{w[8]},{w[9]}]),"
        f"([{w[10]},{w[11]}],[{w[12]},{w[13]}]),[" + ",".join(f"({x},{y})" for x, y in ic) + "])"
    )
    return ctx._run(["cast", "abi-encode", f"f({_VK_TYPE})", value])


def _check_runtime(
    ctx: Context,
    address: str,
    prov: dict[str, Any],
    link_addresses: dict[str, str],
    immutable_values: dict[str, str],
) -> None:
    """Generalized runtime check shared by every Charter-emitted contract this module deploys:
    the deployed runtime at `address`, with the bytes at `prov`'s recorded link and immutable
    offsets zeroed, must hash to `prov["runtimeSha256"]`; those zeroed bytes must equal
    `link_addresses`/`immutable_values` (keyed by `prov["links"]`/`prov["immutables"]`) first.
    PoolSol's own `_check_code` and, once vendored, Groth16Verifier's and HubCustodianSol's
    checks are all this same shape."""
    code = bytearray(bytes.fromhex(ctx.cast("code", address).removeprefix("0x")))
    if len(code) != prov["runtimeLength"]:
        raise ctx.fail(f"{address} runtime is {len(code)} bytes, provenance records {prov['runtimeLength']}")
    expected: dict[int, tuple[int, str]] = {}
    for lib_name, starts in prov.get("links", {}).items():
        for start in starts:
            expected[start] = (20, link_addresses[lib_name])
    for imm_name, starts in prov.get("immutables", {}).items():
        for start in starts:
            expected[start] = (32, immutable_values[imm_name])
    for start, (width, value) in expected.items():
        have = int.from_bytes(code[start : start + width], "big")
        if have != int(value, 16):
            raise ctx.fail(f"{address} runtime bytes at {start} = {hex(have)}, expected {value}")
        code[start : start + width] = bytes(width)
    actual = hashlib.sha256(bytes(code)).hexdigest()
    if actual != prov["runtimeSha256"]:
        raise ctx.fail(
            f"{address} runtime sha256 (links and immutables zeroed) = {actual}, "
            f"provenance records {prov['runtimeSha256']}"
        )


def _check_code(ctx: Context, sol: dict[str, Any], prov: dict[str, Any]) -> None:
    _check_runtime(
        ctx,
        sol["pool"],
        prov,
        link_addresses={"PoseidonT3": sol["poseidonT3"], "PoseidonT4": sol["poseidonT4"]},
        immutable_values={
            "feeAdmin": sol["feeAdmin"],
            "treasury": sol["treasury"],
            "maxBatch": hex(sol["maxBatch"]),
        },
    )


def verify(ctx: Context, action: str) -> None:
    sol = ctx.manifest.get("armadaSol")
    if not sol:
        raise ctx.fail("no armadaSol recorded; run without --verify-only first")
    _check_code(ctx, sol, _provenance())

    verifier = sol.get("groth16Verifier")
    if verifier:
        _check_runtime(ctx, verifier, _groth16_provenance(), link_addresses={}, immutable_values={})
        sealed = ctx.cast("call", verifier, _IS_SEALED_SIG) == "true"
    else:
        sealed = _storage(ctx, sol["pool"], _POOL_SEALED_SLOT) != 0
    if not sealed:
        raise ctx.fail("PoolSol is not sealed; shield/transact/transactOwned revert notSealed")

    mismatches = []
    for n, m in _TESTING_ARTIFACT_CONFIGS:
        stored = (
            ctx.cast("call", verifier, _GET_VERIFICATION_KEY_SIG, str(n), str(m))
            if verifier
            else _stored_vk(ctx, sol["pool"], n, m)
        )
        sepolia = ctx.cast("call", _SEPOLIA_POOL, _GET_VERIFICATION_KEY_SIG, str(n), str(m), chain="sepolia")
        equal = stored.lower() == sepolia.lower()
        print(f"armada_sol vk ({n},{m}): {'EQUAL' if equal else 'MISMATCH'}")
        if not equal:
            mismatches.append((n, m))
    if mismatches:
        raise ctx.fail(f"stored verification keys differ from Sepolia demo3 pool for shapes: {mismatches}")

    charter = ctx.manifest.get("charterHubCustodian")
    if charter:
        hub_prov = _hub_custodian_sol_provenance()
        _check_runtime(
            ctx,
            charter["hubCustodianSol"],
            hub_prov,
            link_addresses={name: charter["frostExternal"] for name in hub_prov.get("links", {})},
            immutable_values={},
        )
        group_key_x = ctx.cast("call", charter["hubCustodianSol"], "groupKeyX()(uint256)")
        group_key_y = ctx.cast("call", charter["hubCustodianSol"], "groupKeyY()(uint256)")
        if to_int(group_key_x) != to_int(charter["groupKeyX"]) or to_int(group_key_y) != to_int(
            charter["groupKeyY"]
        ):
            raise ctx.fail("Charter HubCustodianSol's group key does not match the configured FROST group")

    charter_adjudicator = ctx.manifest.get("charterAdjudicatorSol")
    if charter_adjudicator:
        adj_prov = _adjudicator_sol_provenance()
        _check_runtime(
            ctx,
            charter_adjudicator["adjudicatorSol"],
            adj_prov,
            link_addresses={},
            immutable_values={"pool": charter_adjudicator["pool"]},
        )
        stored_pool = ctx.cast("call", charter_adjudicator["adjudicatorSol"], "pool()(address)")
        if stored_pool.lower() != charter_adjudicator["pool"].lower():
            raise ctx.fail("Charter AdjudicatorSol's pool does not match the configured PoolSol")
        for asset in charter_adjudicator.get("assets", []):
            is_asset = ctx.cast(
                "call", charter_adjudicator["adjudicatorSol"], "isAsset(address)(bool)", asset
            )
            if is_asset != "true":
                raise ctx.fail(f"Charter AdjudicatorSol does not recognize configured asset {asset}")


# ---- Charter cutover prep: provenance readers and the HubCustodianSol/AdjudicatorSol/FROSTExternal
# deploys. `_groth16_provenance()`/`_deploy_groth16_verifier()` stay dead code until
# env/armada-sol/Groth16Verifier.sol is vendored (see the module docstring's last section);
# `_hub_custodian_sol_provenance()`/`_deploy_charter_hub_custodian()` and
# `_adjudicator_sol_provenance()`/`_deploy_charter_adjudicator()` are real -- both HubCustodianSol
# and AdjudicatorSol are vendored -- and run once a target sets `charterHubCustodianGroupKeyFile`.


def _groth16_provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_GROTH16_PROVENANCE.read_text())
    actual = hashlib.sha256(_GROTH16_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(
            f"{_GROTH16_SOURCE} sha256 = {actual}, groth16-verifier-provenance.json records "
            f"{prov['sourceSha256']}"
        )
    return prov


def _hub_custodian_sol_provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_HUB_CUSTODIAN_SOL_PROVENANCE.read_text())
    actual = hashlib.sha256(_HUB_CUSTODIAN_SOL_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(
            f"{_HUB_CUSTODIAN_SOL_SOURCE} sha256 = {actual}, "
            f"hub-custodian-sol-provenance.json records {prov['sourceSha256']}"
        )
    return prov


def _frost_external_bytecode(ctx: Context) -> dict[str, Any]:
    """FROSTExternal's (src/FROSTExternal.sol) creation bytecode from forge's own build artifact
    -- compiled with the project's full dependency graph (frost-secp256k1-evm), not the
    single-file raw-solc path armada-charter's flattened vendored contracts take."""
    if not _FROST_EXTERNAL_ARTIFACT.exists():
        raise ctx.fail(f"{_FROST_EXTERNAL_ARTIFACT} missing; run `forge build` before armada_sol")
    artifact: dict[str, Any] = json.loads(_FROST_EXTERNAL_ARTIFACT.read_text())
    return dict(artifact["bytecode"])


def _deploy_frost_external(ctx: Context) -> tuple[str, int]:
    bytecode = _frost_external_bytecode(ctx)
    receipt = ctx.send("--create", bytecode["object"])
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"FROSTExternal deploy reverted: tx {receipt['transactionHash']}")
    return receipt["contractAddress"], to_int(receipt["gasUsed"])


def _charter_group_key(ctx: Context, params: dict[str, Any]) -> tuple[str, str]:
    """The FROST group public key (X, Y) for Charter's HubCustodianSol, from the frost-signer key
    file named by the armada_sol target's `charterHubCustodianGroupKeyFile` parameter -- the same
    file shape armada_nitro's own `groupKeyFile` reads (frost-signer's group-pubkey.json)."""
    key_file = Path(params["charterHubCustodianGroupKeyFile"])
    path = key_file if key_file.is_absolute() else ctx.state_dir / key_file
    raw = json.loads(path.read_text())
    return raw["x"], raw["y"]


def _deploy_charter_hub_custodian(
    ctx: Context, params: dict[str, Any], prov: dict[str, Any]
) -> tuple[dict[str, Any], int]:
    """Deploys FROSTExternal, then Charter's HubCustodianSol linked against it, with only the
    FROST group key (no revocationDelay, no delegates: FROST-only, operator ruling 2026-12-07)."""
    gas_total = 0
    frost_external, frost_gas = _deploy_frost_external(ctx)
    gas_total += frost_gas

    bytecode = _compile_source(_HUB_CUSTODIAN_SOL_SOURCE, _HUB_CUSTODIAN_SOL_CONTRACT_NAME, prov["solc"])
    code = _link(bytecode, {name: frost_external for name in prov.get("links", {})})

    group_key_x, group_key_y = _charter_group_key(ctx, params)
    args = ctx._run(["cast", "abi-encode", _HUB_CUSTODIAN_SOL_CONSTRUCTOR_SIG, group_key_x, group_key_y])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"HubCustodianSol deploy reverted: tx {receipt['transactionHash']}")
    gas_total += to_int(receipt["gasUsed"])

    charter = {
        "hubCustodianSol": receipt["contractAddress"],
        "frostExternal": frost_external,
        "groupKeyX": group_key_x,
        "groupKeyY": group_key_y,
    }
    return charter, gas_total


def _adjudicator_sol_provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_ADJUDICATOR_SOL_PROVENANCE.read_text())
    actual = hashlib.sha256(_ADJUDICATOR_SOL_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(
            f"{_ADJUDICATOR_SOL_SOURCE} sha256 = {actual}, "
            f"adjudicator-sol-provenance.json records {prov['sourceSha256']}"
        )
    return prov


def _deploy_charter_adjudicator(
    ctx: Context, pool: str, assets: list[str], prov: dict[str, Any]
) -> tuple[dict[str, Any], int]:
    """Deploys Charter's note-native AdjudicatorSol against `pool` (armadaSol's own PoolSol),
    configured with `assets` -- the ERC-20 addresses `isAsset`/`depositFromNote` accept. No
    libraries to link: AdjudicatorSol.sol declares no external library."""
    bytecode = _compile_source(_ADJUDICATOR_SOL_SOURCE, _ADJUDICATOR_SOL_CONTRACT_NAME, prov["solc"])
    code = _link(bytecode, {})
    assets_arg = "[" + ",".join(assets) + "]"
    args = ctx._run(["cast", "abi-encode", _ADJUDICATOR_SOL_CONSTRUCTOR_SIG, pool, assets_arg])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"AdjudicatorSol deploy reverted: tx {receipt['transactionHash']}")
    gas = to_int(receipt["gasUsed"])

    charter = {
        "adjudicatorSol": receipt["contractAddress"],
        "pool": pool,
        "assets": assets,
    }
    return charter, gas
