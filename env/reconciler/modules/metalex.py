"""metalex module: deploy MetaLeX's cybercorps-contracts protocol --
CyberAgreementRegistry, RoundManager and DealManager -- wired to this
environment's USDC (`ctx.manifest["usdc"]["proxy"]`) as the whitelisted
round/deal payment currency.
See docs/ENVIRONMENT.md §6 (metalex row) and env/sources.lock.json
(metalex-cybercorps-contracts).

Upstream's own `script/deploy.s.sol` only supports five hardcoded
mainnet/L2 chain ids, each with its own hardcoded stablecoin address, and
has no fixturenet (31337) entry and no way to pass an arbitrary stable
address -- so this module cannot drive it unedited the way usdc.py drives
stablecoin-evm's own `scripts/deploy/deploy-fiat-token.s.sol` (docs/
ENVIRONMENT.md §4's "an upstream script that cannot be driven without
editing it is a stop-and-report"). Instead,
`script/armada-nitro-fixturenet-deploy.s.sol` -- copied into the cloned
upstream checkout by the image's src-metalex-cybercorps-contracts Docker
build stage, from this repo's own
env/reconciler/metalex_deploy/ArmadaNitroFixturenetDeploy.s.sol (never part
of this repo's own forge project: `forge build`/`forge test` at the repo
root never see it) -- performs the SAME one-time protocol bootstrap
upstream's deploy.s.sol performs (BorgAuth, the IssuanceManager/
CyberCorpSingle/DealManager/RoundManager component factories, the shared
CyberAgreementRegistry + CertificateUriBuilder singletons, CyberCorpFactory)
for any chain id, wires `cyberCorpFactory.setStable` and
`roundManagerFactory.setWhitelistedToken` to the given stable address
instead of a hardcoded table, then calls
`cyberCorpFactory.deployCyberCorp(...)` once -- the same call upstream's
own PRIVATE_KEY_MAIN flow makes -- to deploy one CyberCorp instance's
RoundManager and DealManager, wired to the single shared
CyberAgreementRegistry. Verified against a real local deploy (upstream
commit 1b6f4a6f9bd9d0931f8124edd294ac3cf616dc6d on a bare anvil fixturenet)
while authoring this module.
"""

from __future__ import annotations

from pathlib import Path
from typing import Any

from reconciler.context import Context, resolve_target_mode, to_int
from reconciler.modules import _forge

_METALEX = Path("/src/metalex-cybercorps-contracts")
_SCRIPT_TARGET = "script/armada-nitro-fixturenet-deploy.s.sol:ArmadaNitroFixturenetDeploy"

# src/CyberAgreementRegistry.sol: keccak256("SignatureData(bytes32 contractId,address
# signer,string legalContractUri,string[] globalFields,string[] partyFields,string[]
# globalValues,string[] partyValues)"), a `bytes32 public constant` -- identical on every
# deployment, never read from the chain.
SIGNATUREDATA_TYPEHASH = "0xe37d17c3ab7740aee31093101f9d27d139a5c3b35324b266efe5d085d6486f05"

# The EIP-712 domain type string CyberAgreementRegistry.initialize() hashes into
# DOMAIN_SEPARATOR, with name = "CyberAgreementRegistry", version = "1", chainId =
# block.chainid at initialize time, verifyingContract = address(this).
_EIP712_DOMAIN_TYPEHASH = "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"


def observe(ctx: Context) -> dict[str, Any] | None:
    return ctx.manifest.get("metalex")


def apply(ctx: Context, observed: dict[str, Any] | None) -> tuple[str, int]:
    mode, params = resolve_target_mode(ctx.target["metalex"])

    if mode == "adopt":
        entry = {
            "cyberAgreementRegistry": params["cyberAgreementRegistry"],
            "roundManager": params["roundManager"],
            "dealManager": params["dealManager"],
            "blockNumber": to_int(ctx.cast("block-number")),
        }
        action = (
            "present"
            if observed and observed.get("cyberAgreementRegistry") == entry["cyberAgreementRegistry"]
            else "adopted"
        )
        ctx.manifest["metalex"] = entry
        return action, 0

    # mode == "deploy": an address already on record is never redeployed, even one that
    # turns out to be bad on-chain -- verify() catches that.
    if observed and observed.get("cyberAgreementRegistry"):
        return "present", 0

    usdc_proxy = ctx.manifest["usdc"]["proxy"]
    chain_id = ctx.target["network"]["chainId"]
    env = {
        "DEPLOYER_PRIVATE_KEY": ctx.deployer_key,
        "STABLE_ADDRESS": usdc_proxy,
    }
    receipts = _forge.run_broadcast(
        project_dir=_METALEX,
        script_target=_SCRIPT_TARGET,
        rpc_url=ctx.rpc_url,
        chain_id=chain_id,
        env=env,
    )
    gas_used = _forge.sum_gas_used(receipts)
    returns = receipts["returns"]

    ctx.manifest["metalex"] = {
        "cyberAgreementRegistry": returns["registry"]["value"],
        "roundManager": returns["roundManagerAddress"]["value"],
        "dealManager": returns["dealManagerAddress"]["value"],
        "blockNumber": to_int(ctx.cast("block-number")),
    }
    ctx.manifest.setdefault("gasUsed", {})
    ctx.manifest["gasUsed"]["metalex"] = ctx.manifest["gasUsed"].get("metalex", 0) + gas_used
    return "deployed", gas_used


def _expected_domain_separator(ctx: Context, chain_id: int, verifying_contract: str) -> str:
    """keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("CyberAgreementRegistry"),
    keccak256("1"), chainId, verifyingContract)) -- CyberAgreementRegistry.initialize()'s own
    computation, replayed with `cast keccak` instead of trusting the chain's own answer."""
    typehash = ctx.cast("keccak", _EIP712_DOMAIN_TYPEHASH)[2:]
    name_hash = ctx.cast("keccak", "CyberAgreementRegistry")[2:]
    version_hash = ctx.cast("keccak", "1")[2:]
    chain_hex = f"{chain_id:064x}"
    addr_hex = verifying_contract.lower().removeprefix("0x").rjust(64, "0")
    encoded = "0x" + typehash + name_hash + version_hash + chain_hex + addr_hex
    return ctx.cast("keccak", encoded)


def verify(ctx: Context, action: str) -> None:
    metalex = ctx.manifest.get("metalex")
    if not metalex:
        raise ctx.fail("no metalex addresses recorded; run without --verify-only first")

    registry = metalex["cyberAgreementRegistry"]
    round_manager = metalex["roundManager"]
    deal_manager = metalex["dealManager"]

    for label, address in (
        ("cyberAgreementRegistry", registry),
        ("roundManager", round_manager),
        ("dealManager", deal_manager),
    ):
        code = ctx.cast("code", address)
        if code in ("0x", ""):
            raise ctx.fail(f"{label} {address} has no deployed bytecode")

    typehash = ctx.cast("call", registry, "SIGNATUREDATA_TYPEHASH()(bytes32)")
    if typehash.lower() != SIGNATUREDATA_TYPEHASH.lower():
        raise ctx.fail(
            f"CyberAgreementRegistry.SIGNATUREDATA_TYPEHASH() {typehash} != {SIGNATUREDATA_TYPEHASH}"
        )

    chain_id = to_int(ctx.cast("chain-id"))
    domain_separator = ctx.cast("call", registry, "DOMAIN_SEPARATOR()(bytes32)")
    expected = _expected_domain_separator(ctx, chain_id, registry)
    if domain_separator.lower() != expected.lower():
        raise ctx.fail(f"CyberAgreementRegistry.DOMAIN_SEPARATOR() {domain_separator} != expected {expected}")
