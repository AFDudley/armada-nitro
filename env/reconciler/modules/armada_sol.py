"""armada_sol module: deploy Groth16Verifier.sol and PoolSol, the pool contract that
armada-laconic-mono's armada-sol emits from its Lean declaration
(`armada-sol/ArmadaSol/PoolContract.lean`), next to Armada's own pool.

Both sources are vendored (env/armada-sol/Groth16Verifier.sol, env/armada-sol/PoolSol.sol),
because the monorepo is private and the image clones sources anonymously.
env/armada-sol/groth16-verifier-provenance.json and env/armada-sol/provenance.json each record
the monorepo commit, the source's SHA-256, the solc profile, and the SHA-256 of the runtime
bytecode with the link and immutable offsets zeroed. PoolSol's provenance additionally records
`statement`, the Lean file those bytecode statements are about
(`ArmadaSol/Bytecode/Pool/Code.lean`); Groth16Verifier.sol is hand-written, not Lean-generated
(its own doc comment), so it has no such statement to check against -- its provenance is this
module's own compile, taken as the record. See env/armada-sol/README.md.

Groth16Verifier.sol is PoolSol's verification-key registry and BN254 Groth16 checker, a separate
contract PoolSol reaches only through plain external calls at real 4-byte selectors (`isSealed`,
`verify`, `verifyOwned`) -- zero router/fallback tag dispatch. `registerKey`, `registerOwnedKey`
and `seal` are ordinary external functions the fee admin calls directly; a key, once set, is never
replaced, and `seal()` closes registration for good. PoolSol's constructor takes the fee admin,
the treasury, the verifier's address, the maximum batch and the initial fee ratio, in that order;
it writes the empty-tree root itself and holds no keys of its own. `shield`, `transact`
and `transactOwned` revert with `notSealed` (reached through a staticcall to the verifier's
`isSealed()`) until `seal()` runs on the verifier; `registerKey`/`registerOwnedKey`/`seal` revert
with `alreadySealed` once it has.

apply() compiles each source with solc 0.8.31 under its recorded profile, deploys
Groth16Verifier first, then links PoolSol against it and against the PoseidonT3/PoseidonT4
contracts the armada module records (Armada's own deploy creates them), deploys with the target's
initial fee ratio, then registers the verifying keys of Armada's circuit build
(/src/armada-circuits/build/<n>x<m>/vkey.json) for the shapes that Armada's deploy registers, plus
the real armada-circuits `N+M+3` IC owned shapes this module itself needs
(/src/armada-circuits/build/<n>x<m>_owned/vkey.json, `_OWNED_TESTING_ARTIFACT_CONFIGS`,
registered via `registerOwnedKey`), and seals the verifier.

apply() redeploys when the recorded `monorepoCommit` differs from provenance.json's: a deployed
pool of a different version is not a match, so apply() deploys the current version and replaces
the manifest entry. Each step after the deploy is idempotent: a key whose storage already holds a
nonzero `alpha1.x` is read as already registered and skipped; a verifier whose `isSealed()` already
reads true is read as already sealed, and no registration or `seal()` call is made (every
registration call reverts `alreadySealed` once sealed, so there is nothing left to do). A fresh
deploy, registration and seal in the same run reports action "deployed"; finishing registration or
sealing an existing, unsealed verifier reports "configured"; an existing, already-sealed verifier
reports "present" and sends no transaction.

verify() checks several things, some of them oracles from outside the code under test:
- PoolSol's deployed runtime, with the link and immutable bytes set to zero, has the SHA-256 that
  provenance.json records from the Lean statement; the link bytes are the recorded Poseidon
  addresses; the immutable bytes are the fee admin, the maximum batch and the verifier's address;
- Groth16Verifier's deployed runtime, with its one immutable (feeAdmin) zeroed, has the SHA-256
  that groth16-verifier-provenance.json records from this module's own compile;
- the verifier is sealed (`isSealed()` reads true);
- for each plain shape, the key in the verifier's storage (read by solc's storage layout) is equal
  to the key that the demo3 pool on Sepolia returns from `getVerificationKey`; a missing or zero
  key cannot equal Sepolia's nonzero one, so this also proves the key is present. (Sepolia's
  demo3 pool is Armada's own, pre-Charter-split contract, where `getVerificationKey` still lives
  on the pool itself -- unrelated to Groth16Verifier.sol's own storage layout, which this module
  reads directly since Groth16Verifier.sol exposes no such getter.) Owned shapes have no such
  Sepolia oracle, so verify() only proves each is registered.

A Charter HubCustodianSol is vendored the same way (env/armada-sol/HubCustodianSol.sol,
hub-custodian-sol-provenance.json -- the REAL Charter-emitted, Blanc-verified contract,
armada-laconic-mono @ 67d4732fa; see env/armada-sol/README.md), FROST-only (operator ruling
2026-12-07: no delegate ECDSA keys, no `revocationDelay` -- its constructor takes only the FROST
group key). It links against FROSTExternal (src/FROSTExternal.sol, this repository's own code,
built with `forge build`, never vendored) instead of inlining frost-secp256k1-evm/FROST.sol the
way src/HubCustodian.sol does. `_deploy_charter_hub_custodian()` deploys FROSTExternal fresh, then
HubCustodianSol.sol linked against it, once a target sets `charterHubCustodianGroupKeyFile`.

A Charter ConsensusAppSol is vendored the same way too (env/armada-sol/ConsensusAppSol.sol,
consensusapp-sol-provenance.json -- armada-laconic-mono @ 16ecadc9b), a zero-arg, library-free,
immutable-free contract: `_deploy_consensus_app()` deploys it once, in the same
`charterHubCustodianGroupKeyFile`-gated branch, for use as any channel's `appDefinition`.

A Charter AdjudicatorSol is vendored the same way too (env/armada-sol/AdjudicatorSol.sol,
adjudicator-sol-provenance.json -- the REAL Charter-emitted, full-Nitro-parity, note-native
channel adjudicator, armada-laconic-mono @ dd7013359). Unlike the pre-Nitro-parity version, it
declares its own PoseidonT3 (`ownedNpk`'s libcall) and so has one `links` entry, resolved against
the SAME real PoseidonT3 deployment PoolSol itself links; its only immutable is the pool address
(`immutables.pool`). `_deploy_charter_adjudicator()` deploys it against the pool armadaSol itself
deployed/observed and a target's `charterAdjudicatorAssets` list (symbolic names -- `"usdc"` and
the shared asset registry's `"weth"`/`"wstETH"`/`"waUSDC"` -- resolved to live addresses by
`_resolve_asset()`, never literal addresses baked into target config), in the same
`charterHubCustodianGroupKeyFile`-gated branch as the custodian/ConsensusApp above.

Wave 3 Charter cutover: this module's Charter deploy path is now the SOLE Nitro
adjudicator/custodian this repository deploys -- the Opus `ArmadaNitroAdjudicator.sol`/
`HubCustodian.sol`/`src/nitro/ConsensusApp.sol` and the `armada_nitro` reconciler module that
deployed them are deleted.
"""

from __future__ import annotations

from typing import Any, cast

import hashlib
import json
import subprocess
from pathlib import Path

from reconciler.context import CastError, Context, resolve_target_mode, to_int
from reconciler.modules import _wallet
from reconciler.modules._circuits import CIRCUITS_BUILD_DIR
from reconciler.modules.armada import _SEPOLIA_POOL, _TESTING_ARTIFACT_CONFIGS

# The owned shapes this module's Groth16Verifier registers for the Charter pool's real
# `transactOwned`/`verifyOwned` path (AdjudicatorSol's own `depositFromNote`/`transfer`/
# `reclaim`, each a single-nullifier/single-commitment owned spend, PLUS `depositFromNote`'s
# `depositMerge` held>0 top-up path, a two-nullifier/single-commitment owned spend merging the
# existing held note with the fresh deposit note, PLUS `transfer`'s two-output dual-asset exit
# path, a single-nullifier/two-commitment owned spend that splits a held note into two payout
# notes -- e.g. `[Alice, Hub]` or `[Alice, remainder]` -- for an arbitrary swap amount against a
# non-1:1 Aave v3 `waUSDC` exchange rate) -- armada-circuits' real `N+M+3` IC `TransactOwned`
# build (armada-circuits @ w1-circuits-owned-shapes) has every shape 1x1_owned through
# 8x4_owned; (1, 1), (1, 2) and (2, 1) are the only shapes AdjudicatorSol's own usage needs.
_OWNED_TESTING_ARTIFACT_CONFIGS: list[tuple[int, int]] = [(1, 1), (1, 2), (2, 1)]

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

# PoolSol's constructor takes the fee admin, the treasury, the verifier's address, the maximum
# batch and the initial fee ratio, in that order (out/PoolSol.sol).
_CONSTRUCTOR_SIG = "constructor(address,address,address,uint256,uint128,uint128)"

# `ShapedKey` is (nullifiers, commitments, VerifyingKey), and `VerifyingKey` is
# (artifactsIPFSHash, alpha1, beta2, gamma2, delta2, ic) (out/Groth16Verifier.sol).
_VK_TYPE = "(string,(uint256,uint256),(uint256[2],uint256[2]),(uint256[2],uint256[2]),(uint256[2],uint256[2]),(uint256,uint256)[])"
_REGISTER_KEY_SIG = f"registerKey((uint256,uint256,{_VK_TYPE}))"
_REGISTER_OWNED_KEY_SIG = f"registerOwnedKey((uint256,uint256,{_VK_TYPE}))"
_SEAL_SIG = "seal()"
_IS_SEALED_SIG = "isSealed()(bool)"

# solc's storage layout of Groth16Verifier: `verificationKeys` is the mapping at slot 0,
# `ownedVerificationKeys` at slot 1, `sealed_` at slot 2 (a lone `bool`, read instead through the
# real `isSealed()` getter -- this module never assumes that slot). A `VerifyingKey` takes the
# string at +0, ten words at +1..+14 and the `ic` array at +15 (same layout PoolSol's own registry
# had pre-split; out/Groth16Verifier.sol, armada-sol/ArmadaSol/Bytecode/Pool/Decode.lean).
_VERIFICATION_KEYS_SLOT = 0
_OWNED_VERIFICATION_KEYS_SLOT = 1
_WORD = 1 << 256

_GROTH16_SOURCE = _SOURCE_DIR / "Groth16Verifier.sol"
_GROTH16_PROVENANCE = _SOURCE_DIR / "groth16-verifier-provenance.json"
_GROTH16_CONTRACT_NAME = "Groth16Verifier"
# Groth16Verifier's registry needs the same admin gate PoolSol's own `registerKey`/`seal` used
# before the Wave 3 split (`_send_as(ctx, fee_admin_key, ...)`), so its constructor takes the fee
# admin directly.
_GROTH16_CONSTRUCTOR_SIG = "constructor(address)"

# armada-nitro root (env/reconciler/modules/armada_sol.py -> repo root), to find FROSTExternal's
# `forge build` artifact.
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
# never touches participant authorization types, only the pool it reads notes from. Links its
# own PoseidonT3 (the full-Nitro-parity rebuild's `ownedNpk`), against the SAME real circomlib
# deployment PoolSol itself links (armada module's own poseidonT3 address).
_ADJUDICATOR_SOL_CONSTRUCTOR_SIG = "constructor(address,address[])"

_CONSENSUS_APP_SOL_SOURCE = _SOURCE_DIR / "ConsensusAppSol.sol"
_CONSENSUS_APP_SOL_PROVENANCE = _SOURCE_DIR / "consensusapp-sol-provenance.json"
_CONSENSUS_APP_SOL_CONTRACT_NAME = "ConsensusAppSol"
# Zero-arg: `stateIsSupported` is `pure`, no state, no links, no immutables.
_CONSENSUS_APP_SOL_CONSTRUCTOR_SIG = "constructor()"


def _provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_PROVENANCE.read_text())
    actual = hashlib.sha256(_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(f"{_SOURCE} sha256 = {actual}, provenance.json records {prov['sourceSha256']}")
    return prov


def _groth16_provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_GROTH16_PROVENANCE.read_text())
    actual = hashlib.sha256(_GROTH16_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(
            f"{_GROTH16_SOURCE} sha256 = {actual}, groth16-verifier-provenance.json records "
            f"{prov['sourceSha256']}"
        )
    return prov


def _compile_source(
    source: Path, contract_name: str, profile: dict[str, Any], *, solc: Path = _SOLC
) -> dict[str, Any]:
    """solc's creation bytecode and its link references for `contract_name`, the sole contract
    in the flattened single-file source at `source`, compiled under `profile` (a provenance
    record's `solc` field: `viaIR`, `optimizerRuns`, `evmVersion`, and optionally
    `metadataBytecodeHash` -- AdjudicatorSol.sol's own profile turns the CBOR metadata trailer
    off entirely, `"none"`, so its runtime hash never depends on the compiled file's path; every
    other vendored contract leaves solc's default `"ipfs"` in place). Shared by every Charter-
    emitted contract this module deploys (PoolSol, Groth16Verifier.sol, HubCustodianSol.sol,
    AdjudicatorSol.sol and ConsensusAppSol.sol), since armada-charter's `contract` command emits
    all of them the same way: one flattened file, no imports, with foreign libraries linked by
    name afterward."""
    filename = source.name
    settings: dict[str, Any] = {
        "viaIR": profile["viaIR"],
        "optimizer": {"enabled": True, "runs": profile["optimizerRuns"]},
        "evmVersion": profile["evmVersion"],
        "outputSelection": {
            filename: {contract_name: ["evm.bytecode.object", "evm.bytecode.linkReferences"]}
        },
    }
    if "metadataBytecodeHash" in profile:
        settings["metadata"] = {"bytecodeHash": profile["metadataBytecodeHash"]}
    request = {
        "language": "Solidity",
        "sources": {filename: {"content": source.read_text()}},
        "settings": settings,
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


def _vk_value(n: int, m: int, *, owned: bool = False) -> str:
    """The key of shape (n, m) as a `cast abi-encode` tuple, formatted as Armada's
    `formatVKeyForSolidity` (lib/artifacts.ts) formats it: G2 coordinates swapped, and the
    `QmPOC_<n>x<m>` artifacts hash. `owned=True` reads the real armada-circuits `N+M+3` IC
    `TransactOwned` build (`<n>x<m>_owned/vkey.json`, `ArmadaSol.Bytecode.ConsensusApp`'s sibling
    `TransactOwned.circom` shapes, armada-circuits @ w1-circuits-owned-shapes) instead of the
    plain `Transact` one -- the shape `AdjudicatorSol.depositFromNote`/`transfer`/`reclaim`'s
    own `ownedNpk`/real BN254 Groth16 `verifyOwned` path needs."""
    shape_dir = f"{n}x{m}_owned" if owned else f"{n}x{m}"
    vk = json.loads((CIRCUITS_BUILD_DIR / shape_dir / "vkey.json").read_text())

    def g1(p: list[str]) -> str:
        return f"({p[0]},{p[1]})"

    def g2(p: list[list[str]]) -> str:
        return f"([{p[0][1]},{p[0][0]}],[{p[1][1]},{p[1][0]}])"

    ic = ",".join(g1(p) for p in vk["IC"])
    return (
        f"(QmPOC_{shape_dir},{g1(vk['vk_alpha_1'])},{g2(vk['vk_beta_2'])},{g2(vk['vk_gamma_2'])},"
        f"{g2(vk['vk_delta_2'])},[{ic}])"
    )


def observe(ctx: Context) -> dict[str, Any] | None:
    return ctx.manifest.get("armadaSol")


def _deploy_groth16_verifier(ctx: Context, fee_admin: str) -> tuple[str, int]:
    """Deploys Groth16Verifier.sol fresh and returns (address, gasUsed)."""
    prov = _groth16_provenance()
    code = _link(_compile_source(_GROTH16_SOURCE, _GROTH16_CONTRACT_NAME, prov["solc"]), {})
    args = ctx._run(["cast", "abi-encode", _GROTH16_CONSTRUCTOR_SIG, fee_admin])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"Groth16Verifier deploy reverted: tx {receipt['transactionHash']}")
    return receipt["contractAddress"], to_int(receipt["gasUsed"])


def _resolve_asset(ctx: Context, name: str) -> str:
    """An asset's address by its target-config name: `"usdc"` resolves against the `armada`
    module's own manifest entry (the SAME USDC the pool/adjudicator already use); every other
    name (`"weth"`, `"wstETH"`, `"waUSDC"`) resolves against `ctx.manifest["assets"]`, the shared
    asset registry every other module (weth/lido/aave) writes into."""
    if name == "usdc":
        armada = ctx.manifest.get("armada")
        address = armada.get("usdc") if armada else None
    else:
        address = ctx.manifest.get("assets", {}).get(name)
    if not address:
        raise ctx.fail(
            f"charterAdjudicatorAssets names {name!r}, which has not been reconciled; "
            "run its module before armada_sol (MODULE_ORDER)"
        )
    return cast("str", address)


def apply(ctx: Context, observed: dict[str, Any] | None) -> tuple[str, int]:
    mode, params = resolve_target_mode(ctx.target["armada_sol"])
    if mode != "deploy":
        raise ctx.fail("armada_sol supports only deploy")
    prov = _provenance()

    armada = ctx.manifest.get("armada")
    if not armada or not armada.get("poseidonT3") or not armada.get("poseidonT4"):
        raise ctx.fail(
            "armada has not recorded its Poseidon contracts; run it before armada_sol (MODULE_ORDER)"
        )

    gas_total = 0
    deployed_now = False
    if observed and observed.get("pool") and observed.get("monorepoCommit") == prov["monorepoCommit"]:
        sol = dict(observed)
    else:
        fee_admin = _wallet.address(_FEE_ADMIN_ACCOUNT_INDEX)
        treasury = _wallet.address(_TREASURY_ACCOUNT_INDEX)
        max_batch = int(params["maxBatch"])
        fee_num = int(params["feeNum"])
        fee_den = int(params["feeDen"])

        groth16_verifier, verifier_gas = _deploy_groth16_verifier(ctx, fee_admin)
        gas_total += verifier_gas

        code = _link(
            _compile_source(_SOURCE, "PoolSol", prov["solc"]),
            {"PoseidonT3": armada["poseidonT3"], "PoseidonT4": armada["poseidonT4"]},
        )
        args = ctx._run(
            [
                "cast",
                "abi-encode",
                _CONSTRUCTOR_SIG,
                fee_admin,
                treasury,
                groth16_verifier,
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
            "groth16Verifier": groth16_verifier,
            "monorepoCommit": prov["monorepoCommit"],
        }
        deployed_now = True

    verifier = sol["groth16Verifier"]
    fee_admin_key = _wallet.private_key(_FEE_ADMIN_ACCOUNT_INDEX)
    sealed = ctx.cast("call", verifier, _IS_SEALED_SIG) == "true"
    registered_now = False
    if not sealed:
        for n, m in _TESTING_ARTIFACT_CONFIGS:
            if _key_registered(ctx, verifier, _VERIFICATION_KEYS_SLOT, n, m):
                continue
            value = f"({n},{m},{_vk_value(n, m)})"
            receipt = _send_as(ctx, fee_admin_key, verifier, _REGISTER_KEY_SIG, value)
            if to_int(receipt["status"]) != 1:
                raise ctx.fail(f"registerKey({n},{m}) reverted: tx {receipt['transactionHash']}")
            gas_total += to_int(receipt["gasUsed"])
            registered_now = True
        # Owned shapes (AdjudicatorSol.depositFromNote/transfer/reclaim's real `transactOwned`
        # -> `verifyOwned` path): the real armada-circuits `N+M+3` IC `TransactOwned` build
        # (armada-circuits @ w1-circuits-owned-shapes), registered against
        # `_OWNED_VERIFICATION_KEYS_SLOT`/`_REGISTER_OWNED_KEY_SIG`, separately from the plain
        # shapes `_TESTING_ARTIFACT_CONFIGS` above registers.
        for n, m in _OWNED_TESTING_ARTIFACT_CONFIGS:
            if _key_registered(ctx, verifier, _OWNED_VERIFICATION_KEYS_SLOT, n, m):
                continue
            value = f"({n},{m},{_vk_value(n, m, owned=True)})"
            receipt = _send_as(ctx, fee_admin_key, verifier, _REGISTER_OWNED_KEY_SIG, value)
            if to_int(receipt["status"]) != 1:
                raise ctx.fail(f"registerOwnedKey({n},{m}) reverted: tx {receipt['transactionHash']}")
            gas_total += to_int(receipt["gasUsed"])
            registered_now = True
        receipt = _send_as(ctx, fee_admin_key, verifier, _SEAL_SIG)
        if to_int(receipt["status"]) != 1:
            raise ctx.fail(f"seal() reverted: tx {receipt['transactionHash']}")
        gas_total += to_int(receipt["gasUsed"])
        registered_now = True

    ctx.manifest["armadaSol"] = sol
    pool = sol["pool"]

    # Charter HubCustodianSol/AdjudicatorSol/ConsensusAppSol: deploy once the target sets
    # `charterHubCustodianGroupKeyFile` (env/targets/fixturenet.json does). The SOLE Nitro
    # adjudicator/custodian (Wave 3 cutover: Opus ArmadaNitroAdjudicator/HubCustodian/ConsensusApp
    # and the armada_nitro reconciler module are deleted; this gated block is the only deploy
    # path for the custodian/adjudicator now).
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

            # ConsensusAppSol: a single, zero-arg, immutable-free contract -- deployed once and
            # reused as `appDefinition` for every virtual/ledger channel a target wants it for.
            if _CONSENSUS_APP_SOL_SOURCE.exists() and _CONSENSUS_APP_SOL_PROVENANCE.exists():
                consensus_prov = _consensus_app_sol_provenance()
                consensus_observed = ctx.manifest.get("charterConsensusApp")
                if (
                    consensus_observed
                    and consensus_observed.get("monorepoCommit") == consensus_prov["monorepoCommit"]
                ):
                    ctx.manifest["charterConsensusApp"] = dict(consensus_observed)
                else:
                    consensus_app, consensus_gas = _deploy_consensus_app(ctx, consensus_prov)
                    consensus_app["monorepoCommit"] = consensus_prov["monorepoCommit"]
                    ctx.manifest["charterConsensusApp"] = consensus_app
                    gas_total += consensus_gas
                    charter_action = "deployed"

            # Once the custodian above exists, the note-native channel adjudicator deploys
            # against the SAME pool armadaSol itself just deployed/observed (`pool`, above),
            # configured with the target's asset list (symbolic names -- "usdc" and the shared
            # asset registry's "weth"/"wstETH"/"waUSDC" -- resolved to live addresses, never
            # literal addresses baked into target config ahead of deploy), linked against the
            # SAME real PoseidonT3 deployment PoolSol itself links (`ownedNpk`'s own libcall).
            if _ADJUDICATOR_SOL_SOURCE.exists() and _ADJUDICATOR_SOL_PROVENANCE.exists():
                adj_prov = _adjudicator_sol_provenance()
                assets = [_resolve_asset(ctx, name) for name in params.get("charterAdjudicatorAssets", [])]
                adj_observed = ctx.manifest.get("charterAdjudicatorSol")
                if (
                    adj_observed
                    and adj_observed.get("monorepoCommit") == adj_prov["monorepoCommit"]
                    and adj_observed.get("pool") == pool
                    and adj_observed.get("assets") == assets
                ):
                    ctx.manifest["charterAdjudicatorSol"] = dict(adj_observed)
                else:
                    adjudicator, adjudicator_gas = _deploy_charter_adjudicator(
                        ctx, pool, assets, armada["poseidonT3"], adj_prov
                    )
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


def _storage(ctx: Context, address: str, slot: int) -> int:
    return int(ctx.cast("storage", address, _word(slot)), 16)


def _key_base(ctx: Context, slot: int, n: int, m: int) -> int:
    """The storage slot of the `VerifyingKey` at `slot[n][m]` (`verificationKeys` or
    `ownedVerificationKeys`). `cast index` is offline and takes no --rpc-url, so it runs
    through `_run`."""
    outer = ctx._run(["cast", "index", "uint256", str(n), str(slot)])
    return int(ctx._run(["cast", "index", "uint256", str(m), outer]), 16)


def _key_registered(ctx: Context, address: str, slot: int, n: int, m: int) -> bool:
    """A key is registered once its `alpha1.x` word (the `VerifyingKey` struct's +1 offset) is
    nonzero; `registerKey`/`registerOwnedKey` read the same word to refuse a second write
    (`keyAlreadySet`)."""
    return _storage(ctx, address, _key_base(ctx, slot, n, m) + 1) != 0


def _send_as(ctx: Context, private_key: str, *args: str) -> dict[str, Any]:
    """Sign and publish a transaction with an arbitrary private key, for the calls only
    Groth16Verifier's fee admin may make (`registerKey`, `registerOwnedKey`, `seal`). Mirrors
    `Context.send`, substituting the key."""
    out = ctx._run(["cast", "send", "--private-key", private_key, "--json", "--rpc-url", ctx.rpc_url, *args])
    result: dict[str, Any] = json.loads(out)
    return result


def _stored_vk(ctx: Context, address: str, slot: int, n: int, m: int) -> str:
    """The key of shape (n, m) read from storage at `address`, ABI-encoded the same way
    `getVerificationKey` would return it (Groth16Verifier.sol exposes no such getter; this reads
    solc's own storage layout directly, the same table armada-sol/ArmadaSol/Bytecode/Pool/
    Decode.lean records)."""
    base = _key_base(ctx, slot, n, m)
    head = _storage(ctx, address, base)
    if head & 1:
        raise ctx.fail(
            f"artifactsIPFSHash of shape ({n},{m}) is a long string; the check reads only short ones"
        )
    text = head.to_bytes(32, "big")[: (head & 0xFF) // 2].decode()
    w = [_storage(ctx, address, base + i) for i in range(1, 15)]
    ic_len = _storage(ctx, address, base + 15)
    ic_base = int(ctx._run(["cast", "keccak", _word(base + 15)]), 16)
    ic = [
        (_storage(ctx, address, ic_base + 2 * i), _storage(ctx, address, ic_base + 2 * i + 1))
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
    PoolSol's own `_check_code`, Groth16Verifier's and HubCustodianSol's checks are all this same
    shape."""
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
            "verifier": sol["groth16Verifier"],
            "maxBatch": hex(sol["maxBatch"]),
        },
    )


def _uint(cast_output: str) -> int:
    # `cast call ...(uintN)` pretty-prints large values as "123 [1.23e5]" (this module's own
    # groupKeyX()/groupKeyY() check for Charter HubCustodianSol hits the exact same output shape).
    return to_int(cast_output.split()[0])


def verify(ctx: Context, action: str) -> None:
    sol = ctx.manifest.get("armadaSol")
    if not sol:
        raise ctx.fail("no armadaSol recorded; run without --verify-only first")
    _check_code(ctx, sol, _provenance())

    verifier = sol["groth16Verifier"]
    _check_runtime(
        ctx,
        verifier,
        _groth16_provenance(),
        link_addresses={},
        immutable_values={"feeAdmin": sol["feeAdmin"]},
    )
    sealed = ctx.cast("call", verifier, _IS_SEALED_SIG) == "true"
    if not sealed:
        raise ctx.fail("Groth16Verifier is not sealed; shield/transact/transactOwned revert notSealed")

    mismatches = []
    for n, m in _TESTING_ARTIFACT_CONFIGS:
        stored = _stored_vk(ctx, verifier, _VERIFICATION_KEYS_SLOT, n, m)
        sepolia = ctx.cast(
            "call", _SEPOLIA_POOL, "getVerificationKey(uint256,uint256)", str(n), str(m), chain="sepolia"
        )
        equal = stored.lower() == sepolia.lower()
        print(f"armada_sol vk ({n},{m}): {'EQUAL' if equal else 'MISMATCH'}")
        if not equal:
            mismatches.append((n, m))
    if mismatches:
        raise ctx.fail(f"stored verification keys differ from Sepolia demo3 pool for shapes: {mismatches}")

    # Owned shapes have no Sepolia demo3 oracle to compare against (the circuit release there
    # has no owned circuit either); verify() only proves each configured owned shape is
    # registered (a missing or zero key reads `alpha1.x == 0`, the same sentinel `apply()`'s own
    # idempotency check uses).
    for n, m in _OWNED_TESTING_ARTIFACT_CONFIGS:
        if not _key_registered(ctx, verifier, _OWNED_VERIFICATION_KEYS_SLOT, n, m):
            raise ctx.fail(f"Groth16Verifier owned verification key ({n},{m}) is not registered")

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
        group_key_x = _uint(ctx.cast("call", charter["hubCustodianSol"], "groupKeyX()(uint256)"))
        group_key_y = _uint(ctx.cast("call", charter["hubCustodianSol"], "groupKeyY()(uint256)"))
        if to_int(group_key_x) != to_int(charter["groupKeyX"]) or to_int(group_key_y) != to_int(
            charter["groupKeyY"]
        ):
            raise ctx.fail("Charter HubCustodianSol's group key does not match the configured FROST group")

    charter_consensus_app = ctx.manifest.get("charterConsensusApp")
    if charter_consensus_app:
        consensus_prov = _consensus_app_sol_provenance()
        _check_runtime(
            ctx,
            charter_consensus_app["consensusAppSol"],
            consensus_prov,
            link_addresses={},
            immutable_values={},
        )

    charter_adjudicator = ctx.manifest.get("charterAdjudicatorSol")
    if charter_adjudicator:
        adj_prov = _adjudicator_sol_provenance()
        _check_runtime(
            ctx,
            charter_adjudicator["adjudicatorSol"],
            adj_prov,
            link_addresses={name: sol["poseidonT3"] for name in adj_prov.get("links", {})},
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
    file named by the armada_sol target's `charterHubCustodianGroupKeyFile` parameter
    (frost-signer's group-pubkey.json)."""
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
    ctx: Context, pool: str, assets: list[str], poseidon_t3: str, prov: dict[str, Any]
) -> tuple[dict[str, Any], int]:
    """Deploys Charter's full-Nitro-parity, note-native AdjudicatorSol against `pool` (armadaSol's
    own PoolSol), configured with `assets` -- the ERC-20 addresses `isAsset`/`depositFromNote`
    accept -- and linked against `poseidon_t3` (the SAME real circomlib PoseidonT3 deployment
    PoolSol itself links): the full-Nitro-parity rebuild's `ownedNpk` calls it directly."""
    bytecode = _compile_source(_ADJUDICATOR_SOL_SOURCE, _ADJUDICATOR_SOL_CONTRACT_NAME, prov["solc"])
    code = _link(bytecode, {name: poseidon_t3 for name in prov.get("links", {})})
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


def _consensus_app_sol_provenance() -> dict[str, Any]:
    prov: dict[str, Any] = json.loads(_CONSENSUS_APP_SOL_PROVENANCE.read_text())
    actual = hashlib.sha256(_CONSENSUS_APP_SOL_SOURCE.read_bytes()).hexdigest()
    if actual != prov["sourceSha256"]:
        raise CastError(
            f"{_CONSENSUS_APP_SOL_SOURCE} sha256 = {actual}, "
            f"consensusapp-sol-provenance.json records {prov['sourceSha256']}"
        )
    return prov


def _deploy_consensus_app(ctx: Context, prov: dict[str, Any]) -> tuple[dict[str, Any], int]:
    """Deploys Charter's ConsensusAppSol: zero-arg constructor, no libraries, no immutables."""
    bytecode = _compile_source(_CONSENSUS_APP_SOL_SOURCE, _CONSENSUS_APP_SOL_CONTRACT_NAME, prov["solc"])
    code = _link(bytecode, {})
    args = ctx._run(["cast", "abi-encode", _CONSENSUS_APP_SOL_CONSTRUCTOR_SIG])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    if to_int(receipt["status"]) != 1:
        raise ctx.fail(f"ConsensusAppSol deploy reverted: tx {receipt['transactionHash']}")
    gas = to_int(receipt["gasUsed"])

    charter = {"consensusAppSol": receipt["contractAddress"]}
    return charter, gas
