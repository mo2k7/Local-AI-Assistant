"""Owned JSON object snapshots for contract builders (stdlib only)."""

from __future__ import annotations

import json
from collections.abc import Mapping
from typing import Any


def _check_keys(value: Any) -> None:
    if isinstance(value, dict):
        for key, child in value.items():
            if not isinstance(key, str):
                raise ValueError("JSON object keys must be strings")
            _check_keys(child)
    elif isinstance(value, (list, tuple)):
        for child in value:
            _check_keys(child)


def copy_json_object(value: Mapping[str, Any]) -> dict[str, Any]:
    """Copy a JSON object, rejecting non-string keys, cycles and non-finite values.

    ``json.dumps`` alone coerces numeric keys to strings. The explicit key check
    keeps the shape honest; the round trip detaches nested caller-owned values.
    Errors describe the contract, never the supplied content.
    """
    if not isinstance(value, Mapping):
        raise ValueError("Expected a JSON object")
    try:
        body = dict(value)
        _check_keys(body)
        return json.loads(json.dumps(body, allow_nan=False))
    except (TypeError, ValueError, OverflowError, RecursionError) as exc:
        raise ValueError("Expected a finite JSON object with string keys") from exc
