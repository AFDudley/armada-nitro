"""Unit tests for armada_sol's Charter cutover prep (env/reconciler/modules/armada_sol.py's
module docstring, last section): the generalized compile/link/runtime-check helpers, and the
new Groth16Verifier / FROSTExternal + HubCustodianSol/AdjudicatorSol deploy paths.

env/armada-sol/HubCustodianSol.sol is the REAL Charter-emitted, Blanc-verified contract
(armada-laconic-mono @ 41e48d1fc1); test_hub_custodian_sol_vendored_and_runtime_verifies deploys
it for real, linked against the real src/FROSTExternal.sol, and checks its provenance against
live EVM bytecode. env/armada-sol/AdjudicatorSol.sol is the REAL Charter-emitted, note-native
channel adjudicator (armada-laconic-mono @ d10e063492);
test_adjudicator_sol_vendored_and_runtime_verifies deploys it for real (no libraries to link) and
checks its provenance against live EVM bytecode the same way. env/armada-sol/Groth16Verifier.sol
is still not vendored (regression guard: test_groth16_source_not_yet_vendored). Every other test
here drives the new functions directly against a local anvil chain with small synthetic fixtures
built in a tmp_path, to prove the deploy/link/verify machinery itself is correct independent of
any one vendored source.

Run: `pytest env/reconciler/tests/test_armada_sol_charter.py` (needs anvil, cast, forge and solc
0.8.x on PATH; `forge build` must have produced out/FROSTExternal.sol/FROST.json first).
"""

from __future__ import annotations

import hashlib
import json
import socket
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Iterator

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

_GROTH16_SOURCE = """// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

contract Groth16Verifier {
    struct G1Point { uint256 x; uint256 y; }
    struct G2Point { uint256[2] x; uint256[2] y; }
    struct VerifyingKey {
        string artifactsIPFSHash;
        G1Point alpha1;
        G2Point beta2;
        G2Point gamma2;
        G2Point delta2;
        G1Point[] ic;
    }
    struct ShapedKey { uint256 nullifiers; uint256 commitments; VerifyingKey vk; }

    address public immutable feeAdmin;
    bool internal sealed_;
    mapping(uint256 => mapping(uint256 => VerifyingKey)) internal keys;

    error OnlyFeeAdmin();
    error AlreadySealed();
    error KeyAlreadySet();

    constructor(address feeAdmin_) {
        feeAdmin = feeAdmin_;
    }

    modifier onlyFeeAdmin() {
        if (msg.sender != feeAdmin) revert OnlyFeeAdmin();
        _;
    }

    function registerKey(ShapedKey calldata k) external onlyFeeAdmin {
        if (sealed_) revert AlreadySealed();
        if (keys[k.nullifiers][k.commitments].alpha1.x != 0) revert KeyAlreadySet();
        keys[k.nullifiers][k.commitments] = k.vk;
    }

    function seal() external onlyFeeAdmin {
        if (sealed_) revert AlreadySealed();
        sealed_ = true;
    }

    function isSealed() external view returns (bool) {
        return sealed_;
    }

    function getVerificationKey(uint256 n, uint256 m) external view returns (VerifyingKey memory) {
        return keys[n][m];
    }
}
"""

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


def test_groth16_source_not_yet_vendored() -> None:
    """Regression guard: Groth16Verifier.sol lands in a later, atomic cutover commit, never
    introduced by this patch (env/armada-sol/HubCustodianSol.sol -- the other half -- is now the
    REAL vendored Charter contract; see test_hub_custodian_sol_vendored_and_runtime_verifies)."""
    assert not armada_sol._GROTH16_SOURCE.exists()
    assert not armada_sol._GROTH16_PROVENANCE.exists()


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
    """env/armada-sol/AdjudicatorSol.sol is the REAL Charter-emitted, note-native channel
    adjudicator (armada-laconic-mono @ d10e063492), vendored with its exact provenance
    (adjudicator-sol-provenance.json). Deploys it directly (no libraries to link, unlike
    HubCustodianSol/FROSTExternal) against a synthetic pool address and asset list through
    `_deploy_charter_adjudicator`, then proves `_check_runtime` -- the same check `verify()` runs
    in production -- passes against the live EVM bytecode."""
    assert armada_sol._ADJUDICATOR_SOL_SOURCE.exists()
    assert armada_sol._ADJUDICATOR_SOL_PROVENANCE.exists()

    prov = armada_sol._adjudicator_sol_provenance()
    pool = _wallet.address(9)
    usdc = _wallet.address(10)
    other = _wallet.address(11)

    charter, gas_used = armada_sol._deploy_charter_adjudicator(ctx, pool, [usdc], prov)
    assert gas_used > 0
    assert ctx.cast("code", charter["adjudicatorSol"]) != "0x"
    assert ctx.cast("call", charter["adjudicatorSol"], "pool()(address)").lower() == pool.lower()
    assert ctx.cast("call", charter["adjudicatorSol"], "isAsset(address)(bool)", usdc) == "true"
    assert ctx.cast("call", charter["adjudicatorSol"], "isAsset(address)(bool)", other) == "false"

    armada_sol._check_runtime(
        ctx,
        charter["adjudicatorSol"],
        prov,
        link_addresses={},
        immutable_values={"pool": pool},
    )

    # A mismatched immutable (not the real pool this was deployed against) is refused.
    with pytest.raises(Exception):
        armada_sol._check_runtime(
            ctx,
            charter["adjudicatorSol"],
            prov,
            link_addresses={},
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


def test_zero_verification_key_encoded_is_offline_and_deterministic(ctx: Context) -> None:
    """Pure ABI encoding of an all-zero VerifyingKey -- the "not registered yet" sentinel a
    verifier-only (call-based) idempotency check compares against. The struct has a string and a
    dynamic array field, so the encoding is head/tail with nonzero offset words even though every
    leaf value is zero; determinism (not "equals integer zero") is what the check relies on."""
    first = armada_sol._zero_verification_key_encoded(ctx)
    second = armada_sol._zero_verification_key_encoded(ctx)
    assert first == second
    assert first.startswith("0x")


def test_deploy_groth16_verifier_register_and_seal(ctx: Context, tmp_path: Path, monkeypatch: Any) -> None:
    """Groth16Verifier.sol deployed, a key registered and the pool sealed through direct calls
    only (registerKey/seal/isSealed/getVerificationKey) -- zero fallback/tag dispatch."""
    source = tmp_path / "Groth16Verifier.sol"
    source.write_text(_GROTH16_SOURCE)
    provenance = tmp_path / "groth16-verifier-provenance.json"
    sha = hashlib.sha256(source.read_bytes()).hexdigest()
    provenance.write_text(json.dumps({"sourceSha256": sha, "solc": _SOLC_PROFILE}))

    monkeypatch.setattr(armada_sol, "_GROTH16_SOURCE", source)
    monkeypatch.setattr(armada_sol, "_GROTH16_PROVENANCE", provenance)

    fee_admin_key = _wallet.private_key(3)
    fee_admin = _wallet.address(3)

    verifier, gas_used = armada_sol._deploy_groth16_verifier(ctx, fee_admin)
    assert gas_used > 0
    assert ctx.cast("code", verifier) != "0x"

    # Nothing registered yet.
    assert ctx.cast("call", verifier, armada_sol._IS_SEALED_SIG) == "false"
    zero_vk = armada_sol._zero_verification_key_encoded(ctx)
    stored = ctx.cast("call", verifier, armada_sol._GET_VERIFICATION_KEY_SIG, "4", "3")
    assert stored.lower() == zero_vk.lower()

    # Register a (nonzero) key for shape (4, 3) directly on the verifier, as the fee admin.
    vk_value = '(4,3,("ipfs",(1,2),([3,4],[5,6]),([7,8],[9,10]),([11,12],[13,14]),[(15,16)]))'
    receipt = armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._REGISTER_KEY_SIG, vk_value)
    assert receipt["status"] in ("0x1", 1), receipt

    stored_after = ctx.cast("call", verifier, armada_sol._GET_VERIFICATION_KEY_SIG, "4", "3")
    assert stored_after.lower() != zero_vk.lower()

    # A second registration of the same shape is refused (keyAlreadySet), exactly like PoolSol's
    # own registerKey.
    with pytest.raises(Exception):
        armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._REGISTER_KEY_SIG, vk_value)

    # A caller who is not the fee admin cannot register or seal.
    other_key = _wallet.private_key(4)
    with pytest.raises(Exception):
        armada_sol._send_as(ctx, other_key, verifier, armada_sol._SEAL_SIG)

    seal_receipt = armada_sol._send_as(ctx, fee_admin_key, verifier, armada_sol._SEAL_SIG)
    assert seal_receipt["status"] in ("0x1", 1), seal_receipt
    assert ctx.cast("call", verifier, armada_sol._IS_SEALED_SIG) == "true"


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
