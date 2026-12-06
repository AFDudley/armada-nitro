#!/usr/bin/env python3
"""Behavior check for the MetaLeX fixturenet reconciler module (M8).

Usage:
    python3 env/reconciler/tests/check_metalex_module.py

Prints one single-line JSON object:
    {
      "ok": bool,
      "target_includes_metalex_ok": bool,
      "module_order_ok": bool,
      "sources_lock_pinned_ok": bool,
      "idempotent_manifest_schema_ok": bool,
      "typehash_and_domain_verify_ok": bool
    }

Exits 0 iff ok is true.
"""

from __future__ import annotations

import importlib
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

_REPO_ROOT = Path(__file__).resolve().parents[3]
_ENV_DIR = _REPO_ROOT / "env"
if str(_ENV_DIR) not in sys.path:
    sys.path.insert(0, str(_ENV_DIR))

from reconciler.__main__ import MODULE_ORDER  # noqa: E402
from reconciler.context import Context, ReconcileError  # noqa: E402

SIGNATUREDATA_TYPEHASH = "0xe37d17c3ab7740aee31093101f9d27d139a5c3b35324b266efe5d085d6486f05"
_EIP712_DOMAIN_TYPEHASH_STR = (
    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
)
_CYBER_ADDR = "0x1111111111111111111111111111111111111111"
_ROUND_ADDR = "0x2222222222222222222222222222222222222222"
_DEAL_ADDR = "0x3333333333333333333333333333333333333333"
_USDC_ADDR = "0x4444444444444444444444444444444444444444"
_CHAIN_ID = 31337


def _cast_keccak(data: str) -> str:
    res = subprocess.run(["cast", "keccak", data], capture_output=True, text=True, check=True)
    return res.stdout.strip().lower()


def _expected_domain_separator(chain_id: int, verifying_contract: str) -> str:
    typehash = _cast_keccak(_EIP712_DOMAIN_TYPEHASH_STR)[2:]
    name_hash = _cast_keccak("CyberAgreementRegistry")[2:]
    version_hash = _cast_keccak("1")[2:]
    chain_hex = f"{chain_id:064x}"
    addr_hex = verifying_contract.lower().removeprefix("0x").rjust(64, "0")
    encoded = "0x" + typehash + name_hash + version_hash + chain_hex + addr_hex
    return _cast_keccak(encoded)


def _check_target() -> bool:
    target_path = _ENV_DIR / "targets" / "fixturenet.json"
    if not target_path.exists():
        return False
    target = json.loads(target_path.read_text(encoding="utf-8"))
    entry = target.get("metalex")
    return isinstance(entry, dict) and ("deploy" in entry or "adopt" in entry)


def _check_module_order() -> bool:
    if "metalex" not in MODULE_ORDER:
        return False
    idx = MODULE_ORDER.index("metalex")
    for before in ("usdc", "armada", "armada_nitro"):
        if before not in MODULE_ORDER or MODULE_ORDER.index(before) >= idx:
            return False
    return "funding" in MODULE_ORDER and idx < MODULE_ORDER.index("funding")


def _check_sources_lock() -> bool:
    lock_path = _ENV_DIR / "sources.lock.json"
    dockerfile_path = _REPO_ROOT / "stack" / "container-build" / "cerc-armada-nitro-env" / "Dockerfile"
    if not lock_path.exists() or not dockerfile_path.exists():
        return False
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    pinned = False
    for src in lock.get("sources", []):
        if not isinstance(src, dict):
            continue
        name = str(src.get("name", "")).lower()
        commit = str(src.get("commit", ""))
        repo = str(src.get("repo", ""))
        if "metalex" in name and repo and re.fullmatch(r"[0-9a-fA-F]{40}", commit):
            pinned = True
            break
    if not pinned and isinstance(lock.get("metalex"), dict):
        entry = lock["metalex"]
        has_hash = any(
            isinstance(v, str) and re.fullmatch(r"(0x)?[0-9a-fA-F]{40,64}", v) for v in entry.values()
        )
        pinned = has_hash
    dockerfile_text = dockerfile_path.read_text(encoding="utf-8").lower()
    return pinned and ("metalex" in dockerfile_text)


class _StubContext(Context):
    """Controlled offline Context subclass for unit-testing metalex observe/apply/verify."""

    def __init__(
        self,
        *,
        manifest: dict[str, Any],
        target: dict[str, Any],
        code_map: dict[str, str],
        typehash: str,
        domain_separator: str,
        chain_id: int = _CHAIN_ID,
    ) -> None:
        super().__init__(
            rpc_url="http://127.0.0.1:0",
            state_dir=Path("/tmp"),
            key_file=Path("/dev/null"),
            target=target,
            manifest=manifest,
            verify_only=False,
            module_name="metalex",
        )
        self._code_map = {k.lower(): v for k, v in code_map.items()}
        self._typehash = typehash
        self._domain_separator = domain_separator
        self._chain_id = chain_id
        self.tx_calls: list[tuple[str, ...]] = []

    def cast(self, *args: str, chain: str | None = None) -> str:
        if not args:
            raise AssertionError("empty cast invocation")
        sub = args[0]
        if sub == "code" and len(args) >= 2:
            return self._code_map.get(args[1].lower(), "0x")
        if sub == "chain-id":
            return str(self._chain_id)
        if sub == "call" and len(args) >= 3:
            sig = args[2]
            if "SIGNATUREDATA_TYPEHASH" in sig:
                return self._typehash
            if "DOMAIN_SEPARATOR" in sig:
                return self._domain_separator
        if sub == "keccak" and len(args) >= 2:
            return _cast_keccak(args[1])
        raise AssertionError(f"unexpected cast call in stub: {args}")

    def send(self, *args: str, **kwargs: Any) -> dict[str, Any]:
        self.tx_calls.append(args)
        raise AssertionError(f"unexpected send during idempotent/verify check: {args}")

    def forge(self, *args: str, cwd: str | None = None) -> str:
        self.tx_calls.append(args)
        raise AssertionError(f"unexpected forge during idempotent/verify check: {args}")


def _base_manifest() -> dict[str, Any]:
    return {
        "network": {"name": "fixturenet", "chainId": _CHAIN_ID},
        "usdc": {"proxy": _USDC_ADDR},
        "metalex": {
            "cyberAgreementRegistry": _CYBER_ADDR,
            "roundManager": _ROUND_ADDR,
            "dealManager": _DEAL_ADDR,
            "blockNumber": 12,
        },
        "gasUsed": {},
    }


def _check_idempotent_and_verify() -> tuple[bool, bool]:
    try:
        mod = importlib.import_module("reconciler.modules.metalex")
    except Exception:
        return False, False

    if not all(callable(getattr(mod, fn, None)) for fn in ("observe", "apply", "verify")):
        return False, False

    target: dict[str, Any] = {"metalex": {"deploy": {}}}
    good_code = {
        _CYBER_ADDR: "0x6080604052",
        _ROUND_ADDR: "0x6080604052",
        _DEAL_ADDR: "0x6080604052",
    }
    good_domain = _expected_domain_separator(_CHAIN_ID, _CYBER_ADDR)

    # 1. Idempotency + manifest schema
    idempotent_ok = False
    try:
        ctx = _StubContext(
            manifest=_base_manifest(),
            target=target,
            code_map=good_code,
            typehash=SIGNATUREDATA_TYPEHASH,
            domain_separator=good_domain,
        )
        observed = mod.observe(ctx)
        action, gas_used = mod.apply(ctx, observed)
        mx = ctx.manifest.get("metalex", {})
        schema_ok = (
            isinstance(mx, dict)
            and mx.get("cyberAgreementRegistry") == _CYBER_ADDR
            and mx.get("roundManager") == _ROUND_ADDR
            and mx.get("dealManager") == _DEAL_ADDR
            and isinstance(mx.get("blockNumber"), int)
        )
        idempotent_ok = (
            bool(observed) and action == "present" and gas_used == 0 and not ctx.tx_calls and schema_ok
        )
    except Exception:
        idempotent_ok = False

    # 2. verify() positive + negative checks (typehash, domain separator, empty bytecode)
    verify_ok = False
    try:
        good_ctx = _StubContext(
            manifest=_base_manifest(),
            target=target,
            code_map=good_code,
            typehash=SIGNATUREDATA_TYPEHASH,
            domain_separator=good_domain,
        )
        mod.verify(good_ctx, "present")

        def _must_fail(ctx_obj: _StubContext) -> bool:
            try:
                mod.verify(ctx_obj, "present")
            except ReconcileError:
                return True
            except Exception:
                return False
            return False

        bad_typehash = _must_fail(
            _StubContext(
                manifest=_base_manifest(),
                target=target,
                code_map=good_code,
                typehash="0x" + "00" * 32,
                domain_separator=good_domain,
            )
        )
        bad_domain = _must_fail(
            _StubContext(
                manifest=_base_manifest(),
                target=target,
                code_map=good_code,
                typehash=SIGNATUREDATA_TYPEHASH,
                domain_separator="0x" + "de" * 32,
            )
        )
        bad_code = _must_fail(
            _StubContext(
                manifest=_base_manifest(),
                target=target,
                code_map={**_good_copy(good_code), _DEAL_ADDR: "0x"},
                typehash=SIGNATUREDATA_TYPEHASH,
                domain_separator=good_domain,
            )
        )
        verify_ok = bad_typehash and bad_domain and bad_code and not good_ctx.tx_calls
    except Exception:
        verify_ok = False

    return idempotent_ok, verify_ok


def _good_copy(d: dict[str, str]) -> dict[str, str]:
    return dict(d)


def main() -> int:
    target_ok = _check_target()
    order_ok = _check_module_order()
    lock_ok = _check_sources_lock()
    idempotent_ok, verify_ok = _check_idempotent_and_verify()
    ok = target_ok and order_ok and lock_ok and idempotent_ok and verify_ok
    result = {
        "ok": ok,
        "target_includes_metalex_ok": target_ok,
        "module_order_ok": order_ok,
        "sources_lock_pinned_ok": lock_ok,
        "idempotent_manifest_schema_ok": idempotent_ok,
        "typehash_and_domain_verify_ok": verify_ok,
    }
    print(json.dumps(result))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
