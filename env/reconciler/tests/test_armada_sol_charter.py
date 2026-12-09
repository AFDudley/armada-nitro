"""Unit/integration tests for armada_sol (env/reconciler/modules/armada_sol.py): the generalized
compile/link/runtime-check helpers, and the real vendored Groth16Verifier.sol + PoolSol.sol deploy,
seal and shield path, each run against a local anvil chain -- plus the real vendored
HubCustodianSol.sol and AdjudicatorSol.sol deploy/runtime-check paths.

Groth16Verifier.sol and PoolSol.sol (env/armada-sol/) are the REAL Charter sources vendored from
armada-laconic-mono -- zero PayoutHelper, zero fallback() tag dispatch, real Shield/Transact/
Nullified/Unshield/TransactOwned/PreimageRecorded events. HubCustodianSol.sol (a real 2-of-3
FROST-only custodian, Blanc-verified) and AdjudicatorSol.sol (the real note-native channel
adjudicator) are ALSO vendored now; test_hub_custodian_sol_vendored_and_runtime_verifies and
test_adjudicator_sol_vendored_and_runtime_verifies deploy each for real and check its provenance
against live EVM bytecode the same way test_real_groth16_verifier_.../test_real_poolsol_... do for
the pool half. test_deploy_frost_external_and_charter_hub_custodian keeps driving the
FROSTExternal/HubCustodianSol deploy path against a small synthetic fixture built in a tmp_path,
to prove the deploy/link machinery itself independent of the vendored source.

Run: `pytest env/reconciler/tests/test_armada_sol_charter.py` (needs anvil, cast, forge and solc
0.8.x on PATH; `forge build` must have produced out/FROSTExternal.sol/FROST.json and
out/MockUSDCV2.sol/MockUSDCV2.json first).
"""

from __future__ import annotations

import hashlib
import json
import re
import socket
import subprocess
import sys
import time
from pathlib import Path
from typing import Iterator

import pytest

_REPO_ROOT = Path(__file__).resolve().parents[3]
_ENV_DIR = _REPO_ROOT / "env"
if str(_ENV_DIR) not in sys.path:
    sys.path.insert(0, str(_ENV_DIR))

from reconciler.context import Context  # noqa: E402
from reconciler.modules import _wallet, armada_sol  # noqa: E402

# `_compile_source`'s `solc` default is bound to the image-only _SOLC path at `def` time, so a
# plain `monkeypatch.setattr(armada_sol, "_SOLC", ...)` would never be seen by it. Overriding the
# function's own keyword-only default once, here, is what every test below (and every production
# call site that does not pass `solc=` explicitly) actually runs against: whatever solc 0.8.x is
# on PATH in this environment.
armada_sol._compile_source.__kwdefaults__ = {"solc": Path("solc")}

# anvil's well-known default mnemonic account 0 (also _wallet.MNEMONIC's index 0).
_DEPLOYER_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
_ZERO_ADDRESS = "0x0000000000000000000000000000000000000000"
_ZERO_WORD = "0x" + "00" * 32

# Real circomlib Poseidon bytecode (the same fixture test/helpers/ArmadaNotes.sol etches for
# Armada's own privacy pool) -- PoolSol.sol's `insertLeaf`/`hashPreimage` call the real thing,
# never the compile-time revert stub its own `library PoseidonT3/PoseidonT4` declare.
_POSEIDON_BYTECODE_FILE = _REPO_ROOT / "lib" / "armada-poc" / "lib" / "poseidon_bytecode.json"

# A real, forge-built ERC-20 (lib/armada-poc's CCTP mock) to shield -- not a hand-rolled stub.
_MOCK_USDC_ARTIFACT = _REPO_ROOT / "out" / "MockUSDCV2.sol" / "MockUSDCV2.json"

_HUB_CUSTODIAN_SOL_SOURCE = """// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

library FROST {
    function verifySignature(uint256, uint256, uint256, uint256, uint256, bytes32)
        public
        view
        returns (bool)
    {
        revert("stub: link against the real FROSTExternal");
    }

    function isValidPublicKey(uint256, uint256) public pure returns (bool) {
        revert("stub: link against the real FROSTExternal");
    }
}

contract HubCustodianSol {
    uint256 public groupKeyX;
    uint256 public groupKeyY;

    error InvalidGroupKey();

    constructor(uint256 groupKeyX_, uint256 groupKeyY_) {
        if (!FROST.isValidPublicKey(groupKeyX_, groupKeyY_)) revert InvalidGroupKey();
        groupKeyX = groupKeyX_;
        groupKeyY = groupKeyY_;
    }
}
"""

_SOLC_PROFILE = {"viaIR": False, "optimizerRuns": 200, "evmVersion": "cancun"}


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


@pytest.fixture(scope="module")
def anvil_rpc() -> Iterator[str]:
    port = _free_port()
    proc = subprocess.Popen(
        ["anvil", "--port", str(port), "--silent"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.time() + 20
        while time.time() < deadline:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
                if s.connect_ex(("127.0.0.1", port)) == 0:
                    break
            time.sleep(0.2)
        else:
            raise RuntimeError("anvil did not open its port in time")
        yield f"http://127.0.0.1:{port}"
    finally:
        proc.terminate()
        proc.wait(timeout=10)


@pytest.fixture
def ctx(anvil_rpc: str, tmp_path: Path) -> Context:
    key_file = tmp_path / "deployer.key"
    key_file.write_text(_DEPLOYER_KEY)
    return Context(
        rpc_url=anvil_rpc,
        state_dir=tmp_path,
        key_file=key_file,
        target={},
        manifest={},
        verify_only=False,
        module_name="armada_sol",
    )


def _deploy_poseidon(ctx: Context, library_name: str) -> str:
    """Deploys the real circomlib `library_name` ("PoseidonT3" or "PoseidonT4") bytecode fresh
    and returns its address -- a plain CREATE of the same artifact
    test/helpers/ArmadaNotes.sol's `placePoseidon` etches."""
    data = json.loads(_POSEIDON_BYTECODE_FILE.read_text())
    receipt = ctx.send("--create", data[library_name]["bytecode"])
    assert receipt["status"] in ("0x1", 1), receipt
    return str(receipt["contractAddress"])


def _deploy_mock_usdc(ctx: Context) -> str:
    if not _MOCK_USDC_ARTIFACT.exists():
        pytest.skip(f"{_MOCK_USDC_ARTIFACT} missing; run `forge build` first")
    artifact = json.loads(_MOCK_USDC_ARTIFACT.read_text())
    args = ctx._run(["cast", "abi-encode", "constructor(string,string)", "Mock USDC", "USDC"])
    receipt = ctx.send("--create", artifact["bytecode"]["object"] + args.removeprefix("0x"))
    assert receipt["status"] in ("0x1", 1), receipt
    return str(receipt["contractAddress"])


def test_all_four_charter_contracts_are_vendored() -> None:
    """Regression guard: PoolSol.sol, Groth16Verifier.sol, HubCustodianSol.sol and
    AdjudicatorSol.sol (env/armada-sol/) are ALL real, zero-cheese Charter sources vendored with
    their own provenance -- the full split-verifier pool plus the FROST-only custodian and the
    note-native adjudicator, together."""
    assert armada_sol._SOURCE.exists()
    assert armada_sol._PROVENANCE.exists()
    assert armada_sol._GROTH16_SOURCE.exists()
    assert armada_sol._GROTH16_PROVENANCE.exists()
    assert armada_sol._HUB_CUSTODIAN_SOL_SOURCE.exists()
    assert armada_sol._HUB_CUSTODIAN_SOL_PROVENANCE.exists()
    assert armada_sol._ADJUDICATOR_SOL_SOURCE.exists()
    assert armada_sol._ADJUDICATOR_SOL_PROVENANCE.exists()


def test_hub_custodian_sol_vendored_and_runtime_verifies(ctx: Context, tmp_path: Path) -> None:
    """env/armada-sol/HubCustodianSol.sol is the REAL Charter-emitted, Blanc-verified contract
    (armada-laconic-mono @ 41e48d1fc1), vendored with its exact provenance
    (hub-custodian-sol-provenance.json). Deploys FROSTExternal (src/FROSTExternal.sol, this
    repository's real code) and the vendored HubCustodianSol linked against it through
    `_deploy_charter_hub_custodian`, then proves `_check_runtime` -- the same check `verify()`
    runs in production -- passes against the live EVM bytecode."""
    assert armada_sol._HUB_CUSTODIAN_SOL_SOURCE.exists()
    assert armada_sol._HUB_CUSTODIAN_SOL_PROVENANCE.exists()

    prov = armada_sol._hub_custodian_sol_provenance()
    group_key_x, group_key_y = _wallet.public_key_xy(_wallet.private_key(5))
    group_key_file = tmp_path / "group-pubkey.json"
    group_key_file.write_text(json.dumps({"x": group_key_x, "y": group_key_y}))
    params = {"charterHubCustodianGroupKeyFile": str(group_key_file)}

    charter, gas_used = armada_sol._deploy_charter_hub_custodian(ctx, params, prov)
    assert gas_used > 0
    assert ctx.cast("code", charter["frostExternal"]) != "0x"
    assert ctx.cast("code", charter["hubCustodianSol"]) != "0x"

    armada_sol._check_runtime(
        ctx,
        charter["hubCustodianSol"],
        prov,
        link_addresses={"FROST": charter["frostExternal"]},
        immutable_values={},
    )

    assert int(ctx.cast("call", charter["hubCustodianSol"], "groupKeyX()(uint256)").split()[0], 10) == int(
        group_key_x, 16
    )
    assert int(ctx.cast("call", charter["hubCustodianSol"], "groupKeyY()(uint256)").split()[0], 10) == int(
        group_key_y, 16
    )

    # A mismatched link address (not the real FROSTExternal this was deployed against) is refused.
    with pytest.raises(Exception):
        armada_sol._check_runtime(
            ctx,
            charter["hubCustodianSol"],
            prov,
            link_addresses={"FROST": charter["hubCustodianSol"]},
            immutable_values={},
        )


def test_adjudicator_sol_vendored_and_runtime_verifies(ctx: Context) -> None:
    """env/armada-sol/AdjudicatorSol.sol is the REAL Charter-emitted, full-Nitro-parity,
    note-native channel adjudicator (armada-laconic-mono @ dd7013359), vendored with its exact
    provenance (adjudicator-sol-provenance.json). Deploys it (linked against a real PoseidonT3,
    the full-Nitro-parity rebuild's `ownedNpk` libcall) against a synthetic pool address and
    asset list through `_deploy_charter_adjudicator`, then proves `_check_runtime` -- the same
    check `verify()` runs in production -- passes against the live EVM bytecode."""
    assert armada_sol._ADJUDICATOR_SOL_SOURCE.exists()
    assert armada_sol._ADJUDICATOR_SOL_PROVENANCE.exists()

    prov = armada_sol._adjudicator_sol_provenance()
    pool = _wallet.address(9)
    usdc = _wallet.address(10)
    other = _wallet.address(11)
    poseidon_t3 = _deploy_poseidon(ctx, "PoseidonT3")

    charter, gas_used = armada_sol._deploy_charter_adjudicator(ctx, pool, [usdc], poseidon_t3, prov)
    assert gas_used > 0
    assert ctx.cast("code", charter["adjudicatorSol"]) != "0x"
    assert ctx.cast("call", charter["adjudicatorSol"], "pool()(address)").lower() == pool.lower()
    assert ctx.cast("call", charter["adjudicatorSol"], "isAsset(address)(bool)", usdc) == "true"
    assert ctx.cast("call", charter["adjudicatorSol"], "isAsset(address)(bool)", other) == "false"

    armada_sol._check_runtime(
        ctx,
        charter["adjudicatorSol"],
        prov,
        link_addresses={"PoseidonT3": poseidon_t3},
        immutable_values={"pool": pool},
    )

    # A mismatched immutable (not the real pool this was deployed against) is refused.
    with pytest.raises(Exception):
        armada_sol._check_runtime(
            ctx,
            charter["adjudicatorSol"],
            prov,
            link_addresses={"PoseidonT3": poseidon_t3},
            immutable_values={"pool": usdc},
        )


def test_compile_source_and_link_and_check_runtime_roundtrip(ctx: Context, tmp_path: Path) -> None:
    """The generalized _compile_source/_link/_check_runtime trio (armada_sol's refactor of what
    used to be PoolSol-only _compile/_link/_check_code) on an arbitrary contract with one linked
    library and one address immutable -- exactly the shape PoolSol, Groth16Verifier and
    HubCustodianSol all share."""
    source = tmp_path / "Widget.sol"
    source.write_text(
        """// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

library Helper {
    function helloWorld() public pure returns (uint256) {
        return 42;
    }
}

contract Widget {
    address public immutable owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function callHelper() external pure returns (uint256) {
        return Helper.helloWorld();
    }
}
"""
    )

    bytecode = armada_sol._compile_source(source, "Widget", _SOLC_PROFILE, solc=Path("solc"))
    assert bytecode["linkReferences"], "Widget must reference Helper as a linked library"

    helper_address = _wallet.address(1)
    owner_address = _wallet.address(2)
    code = armada_sol._link(bytecode, {"Helper": helper_address})
    assert helper_address.lower().removeprefix("0x") in code.lower()

    args = ctx._run(["cast", "abi-encode", "constructor(address)", owner_address])
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    assert receipt["status"] in ("0x1", 1), receipt
    widget = receipt["contractAddress"]

    # Build the expected provenance the same way armada-charter's statement would: runtime with
    # the immutable zeroed, hashed. A second, throwaway solc call selects
    # evm.deployedBytecode.immutableReferences to locate the exact offset deterministically
    # (deployedBytecode is not part of _compile_source's own output: PoolSol-style provenance
    # ships this offset precomputed, the way armada-charter's Lean statement already does).
    request = {
        "language": "Solidity",
        "sources": {"Widget.sol": {"content": source.read_text()}},
        "settings": {
            "viaIR": _SOLC_PROFILE["viaIR"],
            "optimizer": {"enabled": True, "runs": _SOLC_PROFILE["optimizerRuns"]},
            "evmVersion": _SOLC_PROFILE["evmVersion"],
            "outputSelection": {"Widget.sol": {"Widget": ["evm.deployedBytecode.immutableReferences"]}},
        },
    }
    solc_result = subprocess.run(
        ["solc", "--standard-json"], input=json.dumps(request), capture_output=True, text=True
    )
    assert solc_result.returncode == 0, solc_result.stderr
    immutable_refs = json.loads(solc_result.stdout)["contracts"]["Widget.sol"]["Widget"]["evm"][
        "deployedBytecode"
    ]["immutableReferences"]
    (owner_offset,) = {ref["start"] for refs in immutable_refs.values() for ref in refs}

    runtime = bytearray(bytes.fromhex(ctx.cast("code", widget).removeprefix("0x")))
    zeroed = bytearray(runtime)
    zeroed[owner_offset : owner_offset + 32] = bytes(32)
    found = owner_offset
    prov = {
        "runtimeLength": len(runtime),
        "runtimeSha256": hashlib.sha256(bytes(zeroed)).hexdigest(),
        "links": {},
        "immutables": {"owner": [found]},
    }

    armada_sol._check_runtime(ctx, widget, prov, link_addresses={}, immutable_values={"owner": owner_address})

    with pytest.raises(Exception):
        armada_sol._check_runtime(
            ctx, widget, prov, link_addresses={}, immutable_values={"owner": helper_address}
        )


def test_real_groth16_verifier_matches_provenance_registers_seals_and_has_no_fallback(
    ctx: Context,
) -> None:
    """The REAL vendored env/armada-sol/Groth16Verifier.sol: its runtime (with the one
    `feeAdmin` immutable zeroed) hashes to groth16-verifier-provenance.json's recorded
    runtimeSha256; registerKey/seal work from the fee admin only; a second registration of the
    same shape reverts keyAlreadySet(); isSealed() flips false -> true; a post-seal registerKey
    reverts alreadySealed(); and the contract has ZERO fallback() -- an unrecognized 4-byte
    selector reverts outright, never a router/tag dispatch to some other function."""
    fee_admin_key = _wallet.private_key(3)
    fee_admin = _wallet.address(3)
    other_key = _wallet.private_key(4)
    other_address = _wallet.address(4)

    verifier, gas_used = armada_sol._deploy_groth16_verifier(ctx, fee_admin)
    assert gas_used > 0
    assert ctx.cast("code", verifier) != "0x"

    prov = armada_sol._groth16_provenance()
    armada_sol._check_runtime(
        ctx, verifier, prov, link_addresses={}, immutable_values={"feeAdmin": fee_admin}
    )
    with pytest.raises(Exception):
        armada_sol._check_runtime(
            ctx, verifier, prov, link_addresses={}, immutable_values={"feeAdmin": other_address}
        )

    # Nothing registered, not sealed yet.
    assert ctx.cast("call", verifier, armada_sol._IS_SEALED_SIG) == "false"
    assert not armada_sol._key_registered(ctx, verifier, armada_sol._VERIFICATION_KEYS_SLOT, 4, 3)

    # Register a (nonzero) key for shape (4, 3) directly on the verifier, as the fee admin.
    vk_value = '(4,3,("ipfs",(1,2),([3,4],[5,6]),([7,8],[9,10]),([11,12],[13,14]),[(15,16)]))'
    receipt = armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._REGISTER_KEY_SIG, vk_value)
    assert receipt["status"] in ("0x1", 1), receipt
    assert armada_sol._key_registered(ctx, verifier, armada_sol._VERIFICATION_KEYS_SLOT, 4, 3)

    # A second registration of the same shape is refused (keyAlreadySet).
    with pytest.raises(Exception):
        armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._REGISTER_KEY_SIG, vk_value)

    # A caller who is not the fee admin cannot register or seal.
    with pytest.raises(Exception):
        armada_sol._send_as(ctx, other_key, verifier, armada_sol._SEAL_SIG)

    seal_receipt = armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._SEAL_SIG)
    assert seal_receipt["status"] in ("0x1", 1), seal_receipt
    assert ctx.cast("call", verifier, armada_sol._IS_SEALED_SIG) == "true"

    # alreadySealed: even a brand-new shape's registerKey is refused once sealed.
    with pytest.raises(Exception):
        armada_sol._send_as(
            ctx,
            fee_admin_key,
            verifier,
            armada_sol._REGISTER_KEY_SIG,
            '(1,1,("ipfs",(1,2),([3,4],[5,6]),([7,8],[9,10]),([11,12],[13,14]),[(15,16),(17,18)]))',
        )

    # Zero fallback(): an unrecognized 4-byte selector reverts outright.
    with pytest.raises(Exception):
        ctx.cast("call", verifier, "--data", "0xdeadbeef")


def test_real_poolsol_matches_provenance_seals_and_shields_a_real_erc20(ctx: Context) -> None:
    """The REAL vendored env/armada-sol/PoolSol.sol, linked against real circomlib Poseidon
    libraries and a real deployed Groth16Verifier.sol: its runtime (with the PoseidonT3/
    PoseidonT4 links and the feeAdmin/treasury/verifier/maxBatch immutables zeroed) hashes to
    provenance.json's recorded runtimeSha256 -- the same byte-for-byte statement
    ArmadaSol/Bytecode/Pool/Code.lean makes in armada-laconic-mono. `shield` reverts notSealed()
    before the verifier is sealed, and zeroShieldAmount() for a zero-value request; once sealed,
    it transfers a real ERC-20 into the pool, records a real Poseidon commitment preimage, and
    advances merkleRoot() off the empty-tree root."""
    fee_admin_key = _wallet.private_key(3)
    fee_admin = _wallet.address(3)
    treasury = _wallet.address(9)

    poseidon_t3 = _deploy_poseidon(ctx, "PoseidonT3")
    poseidon_t4 = _deploy_poseidon(ctx, "PoseidonT4")
    verifier, _ = armada_sol._deploy_groth16_verifier(ctx, fee_admin)

    prov = armada_sol._provenance()
    code = armada_sol._link(
        armada_sol._compile_source(armada_sol._SOURCE, "PoolSol", prov["solc"]),
        {"PoseidonT3": poseidon_t3, "PoseidonT4": poseidon_t4},
    )
    max_batch = 10
    args = ctx._run(
        [
            "cast",
            "abi-encode",
            armada_sol._CONSTRUCTOR_SIG,
            fee_admin,
            treasury,
            verifier,
            str(max_batch),
            "1",
            "200",
        ]
    )
    receipt = ctx.send("--create", "0x" + code + args.removeprefix("0x"))
    assert receipt["status"] in ("0x1", 1), receipt
    pool = receipt["contractAddress"]

    armada_sol._check_runtime(
        ctx,
        pool,
        prov,
        link_addresses={"PoseidonT3": poseidon_t3, "PoseidonT4": poseidon_t4},
        immutable_values={
            "feeAdmin": fee_admin,
            "treasury": treasury,
            "verifier": verifier,
            "maxBatch": hex(max_batch),
        },
    )

    empty_tree_root = ctx.cast("call", pool, "merkleRoot()(bytes32)")
    assert empty_tree_root == hex(
        9493149700940509817378043077993653487291699154667385859234945399563579865744
    )

    usdc = _deploy_mock_usdc(ctx)
    shield_value = 100_000
    mint_receipt = ctx.send(usdc, "mint(address,uint256)", ctx.deployer_address, str(shield_value))
    assert mint_receipt["status"] in ("0x1", 1), mint_receipt
    approve_receipt = ctx.send(usdc, "approve(address,uint256)", pool, str(shield_value))
    assert approve_receipt["status"] in ("0x1", 1), approve_receipt

    shield_sig = "shield(((bytes32,(uint8,address,uint256),uint120),(bytes32[3],bytes32))[],address)"
    npk = "0x" + "11" * 32

    def shield_args(value: int) -> str:
        return f"[(({npk},(0,{usdc},0),{value}),([{_ZERO_WORD},{_ZERO_WORD},{_ZERO_WORD}],{_ZERO_WORD}))]"

    # notSealed: shield reverts before the verifier is sealed.
    with pytest.raises(Exception):
        ctx.send(pool, shield_sig, shield_args(shield_value), _ZERO_ADDRESS)

    seal_receipt = armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._SEAL_SIG)
    assert seal_receipt["status"] in ("0x1", 1), seal_receipt
    assert ctx.cast("call", verifier, armada_sol._IS_SEALED_SIG) == "true"

    # zeroShieldAmount: a zero-value request still reverts once sealed.
    with pytest.raises(Exception):
        ctx.send(pool, shield_sig, shield_args(0), _ZERO_ADDRESS)

    shield_receipt = ctx.send(pool, shield_sig, shield_args(shield_value), _ZERO_ADDRESS)
    assert shield_receipt["status"] in ("0x1", 1), shield_receipt

    pool_balance = ctx.cast("call", usdc, "balanceOf(address)(uint256)", pool)
    assert pool_balance.split()[0] == str(shield_value)

    fee = shield_value // 200  # feeNum=1, feeDen=200
    base_value = shield_value - fee
    token_word = ctx._run(["cast", "to-uint256", usdc])
    value_word = ctx._run(["cast", "to-uint256", str(base_value)])
    commitment = ctx.cast(
        "call", poseidon_t4, "poseidon(bytes32[3])(bytes32)", f"[{npk},{token_word},{value_word}]"
    )

    preimage = ctx.cast(
        "call",
        pool,
        "preimageOf(bytes32)((bytes32,(uint8,address,uint256),uint120))",
        commitment,
    )
    # cast prints the tuple with a checksummed address and a human-readable "[1e5]" suffix on
    # the value; match structurally rather than the exact formatting.
    match = re.match(r"\((0x[0-9a-fA-F]+), \(0, (0x[0-9a-fA-F]+), 0\), (\d+)", preimage)
    assert match, preimage
    assert match.group(1).lower() == npk.lower()
    assert match.group(2).lower() == usdc.lower()
    assert int(match.group(3)) == base_value

    root_after_shield = ctx.cast("call", pool, "merkleRoot()(bytes32)")
    assert root_after_shield != empty_tree_root


def test_deploy_frost_external_and_charter_hub_custodian(ctx: Context, tmp_path: Path) -> None:
    """FROSTExternal (src/FROSTExternal.sol, this repository's real code) deployed and linked
    into a synthetic HubCustodianSol: the constructor's `FROST.isValidPublicKey` call reaches the
    REAL frost-secp256k1-evm implementation through the link, not the stub body."""
    # _deploy_charter_hub_custodian deploys its own FROSTExternal internally; this standalone
    # call proves _deploy_frost_external works in isolation too, against a separate address.
    standalone_frost_external, standalone_gas = armada_sol._deploy_frost_external(ctx)
    assert standalone_gas > 0
    assert ctx.cast("code", standalone_frost_external) != "0x"

    source = tmp_path / "HubCustodianSol.sol"
    source.write_text(_HUB_CUSTODIAN_SOL_SOURCE)
    prov = {"solc": _SOLC_PROFILE, "links": {"FROST": [0]}}

    group_key_x, group_key_y = _wallet.public_key_xy(_wallet.private_key(5))
    group_key_file = tmp_path / "group-pubkey.json"
    group_key_file.write_text(json.dumps({"x": group_key_x, "y": group_key_y}))
    params = {"charterHubCustodianGroupKeyFile": str(group_key_file)}

    monkeypatch_source = armada_sol._HUB_CUSTODIAN_SOL_SOURCE
    try:
        armada_sol._HUB_CUSTODIAN_SOL_SOURCE = source
        charter, gas_used = armada_sol._deploy_charter_hub_custodian(ctx, params, prov)
    finally:
        armada_sol._HUB_CUSTODIAN_SOL_SOURCE = monkeypatch_source

    assert gas_used > 0
    assert charter["frostExternal"] != standalone_frost_external
    assert ctx.cast("code", charter["frostExternal"]) != "0x"
    assert ctx.cast("code", charter["hubCustodianSol"]) != "0x"
    assert int(ctx.cast("call", charter["hubCustodianSol"], "groupKeyX()(uint256)").split()[0], 10) == int(
        group_key_x, 16
    )
    assert int(ctx.cast("call", charter["hubCustodianSol"], "groupKeyY()(uint256)").split()[0], 10) == int(
        group_key_y, 16
    )

    # An off-curve "group key" is refused: the real FROSTExternal link rejects it (not the stub,
    # which only ever reverts with "stub: ..."). `cast send`'s decoded revert reason
    # ("InvalidGroupKey") lands in its JSON stdout, which Context._run does not surface in the
    # exception text (same as every other deploy failure this reconciler raises) -- the
    # observable contract here is that the deploy raises at all, confirmed independently above
    # (manual `cast send`) to be this exact custom error.
    bad_key_file = tmp_path / "bad-group-pubkey.json"
    bad_key_file.write_text(json.dumps({"x": "0x1", "y": "0x2"}))
    bad_params = {"charterHubCustodianGroupKeyFile": str(bad_key_file)}
    try:
        armada_sol._HUB_CUSTODIAN_SOL_SOURCE = source
        with pytest.raises(Exception):
            armada_sol._deploy_charter_hub_custodian(ctx, bad_params, prov)
    finally:
        armada_sol._HUB_CUSTODIAN_SOL_SOURCE = monkeypatch_source
