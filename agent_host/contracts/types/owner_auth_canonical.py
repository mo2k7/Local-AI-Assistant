"""Canonical JSON and the signing payload for owner signatures (D-01 phase 8).

Stdlib only (Ring 0). The Swift twin is
ui/AIAgentUI/Security/OwnerAuth/OwnerAuthCanonical.swift; tests/fixtures/owner_auth/vectors.json
pins both. Rules (a strict subset of RFC 8785):

- object keys match ``[a-z][a-z0-9_]{0,63}`` at every depth, so sorting is plain byte order;
- integers only, |n| <= 2**53 - 1; true, false, null; no floats (1.0 and 1e3 included), no NaN;
- strings are the exact Unicode scalars, UTF-8, NEVER normalised (no NFC). Escaped: '"' and
  '\\', U+0008 \\b, U+000C \\f, U+000A \\n, U+000D \\r, U+0009 \\t, other U+0000..U+001F as
  \\u00xx (lowercase hex). Everything else literal (U+007F, U+2028, '/', non-ASCII). Lone
  surrogates are refused;
- no whitespace; depth <= 8; <= 1,000 items per array; <= 64 keys per object; <= 65,536 bytes.
"""

from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Mapping
from typing import Any

SIGNATURE_VERSION = 1
#: Top-level request keys that are never signed (P8-D2). Nothing else is excluded.
EXCLUDED_PARAM_KEYS: frozenset[str] = frozenset(
    {"correlation_id", "owner_auth", "owner_authenticated", "previous_owner_auth"}
)
MAX_CANONICAL_BYTES = 65_536
MAX_DEPTH = 8
MAX_ARRAY_ITEMS = 1_000
MAX_OBJECT_KEYS = 64
MAX_SAFE_INTEGER = 2**53 - 1
_KEY = re.compile(r"[a-z][a-z0-9_]{0,63}")


class CanonicalError(ValueError):
    """The value has no canonical form, so the request can't be bound to a signature."""


def _check(value: Any, depth: int) -> None:
    if depth > MAX_DEPTH:
        raise CanonicalError("nested too deeply")
    if value is None or isinstance(value, (bool, str)):  # bool before int: bool is an int
        return
    if isinstance(value, int):
        if abs(value) > MAX_SAFE_INTEGER:
            raise CanonicalError("integer out of range")
        return
    if isinstance(value, list):
        if len(value) > MAX_ARRAY_ITEMS:
            raise CanonicalError("too many array items")
        for item in value:
            _check(item, depth + 1)
        return
    if isinstance(value, dict):
        if len(value) > MAX_OBJECT_KEYS:
            raise CanonicalError("too many keys")
        for key, item in value.items():
            if not isinstance(key, str) or _KEY.fullmatch(key) is None:
                raise CanonicalError("keys must be lower-case ASCII snake_case")
            _check(item, depth + 1)
        return
    raise CanonicalError(f"unsupported type {type(value).__name__}")  # float, tuple, bytes …


def canonical_json(value: Any) -> bytes:
    """The canonical UTF-8 bytes of ``value`` (decoded JSON values, never raw text: P8-D18)."""
    _check(value, 0)
    text = json.dumps(
        value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False
    )
    try:
        data = text.encode("utf-8")  # strict: a lone surrogate raises
    except UnicodeEncodeError as exc:
        raise CanonicalError("lone surrogate") from exc
    if len(data) > MAX_CANONICAL_BYTES:
        raise CanonicalError("too large")
    return data


def signed_params(params: Mapping[str, Any]) -> dict[str, Any]:
    """``params`` without the four excluded top-level keys."""
    return {key: value for key, value in params.items() if key not in EXCLUDED_PARAM_KEYS}


def params_sha256(params: Mapping[str, Any]) -> str:
    """Lowercase hex SHA-256 of the canonical signed params."""
    return hashlib.sha256(canonical_json(signed_params(params))).hexdigest()


def signing_payload(*, method: str, params_digest: str, nonce: str, issued_at_ms: int) -> bytes:
    """The exact bytes the owner key signs (and the backend verifies)."""
    return canonical_json(
        {
            "v": SIGNATURE_VERSION,
            "method": method,
            "params_sha256": params_digest,
            "nonce": nonce,
            "issued_at_ms": issued_at_ms,
        }
    )


def key_fingerprint(spki_der: bytes) -> str:
    """32 lowercase hex: the first 16 bytes of SHA-256(SubjectPublicKeyInfo DER) (P8-D3)."""
    return hashlib.sha256(spki_der).hexdigest()[:32]
