#!/usr/bin/env python3
"""Regenerate only python_signed_* cases with the public TEST ONLY RFC6979 key.

All canonical, rejected, params, payload, Swift and adversarial vectors remain
unchanged. This development tool never loads application credentials/Keychain.
"""
from __future__ import annotations

import base64
import json
from pathlib import Path

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec

TEST_SCALAR = "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721"


def main() -> None:
    path = Path(__file__).resolve().parents[1] / "tests/fixtures/owner_auth/vectors.json"
    document = json.loads(path.read_text())
    signatures = document["signatures"]
    if signatures["private_scalar_hex"] != TEST_SCALAR or "TEST ONLY" not in signatures["comment"]:
        raise SystemExit("Refusing a fixture that does not use the public TEST ONLY scalar")
    key = ec.derive_private_key(int(TEST_SCALAR, 16), ec.SECP256R1())
    payloads = {p["name"]: p["payload_utf8"].encode() for p in document["payloads"]}
    for case in signatures["cases"]:
        if not case["name"].startswith("python_signed_"):
            continue
        if case["signed_by"] != "python" or case["valid"] is not True:
            raise SystemExit("Refusing an unexpected python_signed_* case")
        signed = key.sign(payloads[case["payload_name"]],
                          ec.ECDSA(hashes.SHA256(), deterministic_signing=True))
        case["sig_der_b64"] = base64.b64encode(signed).decode()
    path.write_text(json.dumps(document, ensure_ascii=True, indent=2) + "\n")


if __name__ == "__main__":
    main()
