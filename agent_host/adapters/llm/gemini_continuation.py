"""Gemini native continuation codec (Session 7, ADR-0002).

A continuation is the complete ``types.Content`` list exactly as the SDK returned it: thought
parts, function calls and their ``thought_signature`` bytes. It is serialized with the SDK's
own pydantic JSON (URL-safe base64 for bytes), stamped with provider, model and format, and
digested so tampering fails closed. Signatures are never decoded, rewritten, shown or made up:
the documented strings that skip Google's signature validator are refused here.
"""

from __future__ import annotations

import hashlib
import json
from collections.abc import Sequence
from typing import Any, Final

from google.genai import types

from agent_host.contracts.types.provider import ContinuationFormat

#: Google documents these as validator bypasses. This app never sends one (spec §3.2).
FORBIDDEN_SIGNATURES: Final = ("skip_thought_signature_validator",
                               "context_engineering_is_the_way_to_go")
_FORBIDDEN_BYTES: Final = tuple(s.encode() for s in FORBIDDEN_SIGNATURES)
FORMAT: Final = ContinuationFormat.GEMINI_CONTENTS.value
MAX_BYTES: Final = 64 * 1024 * 1024


class ContinuationError(ValueError):
    """The stored continuation is unsupported, malformed or tampered with."""


class ContinuationMismatch(ContinuationError):
    """The continuation belongs to another provider or model: start a new one."""


def normalize_model(model: str) -> str:
    return (model or "").strip().lower().removeprefix("models/")


def _digest(contents: list[Any]) -> str:
    text = json.dumps(contents, sort_keys=True, separators=(",", ":"))
    return "sha256:" + hashlib.sha256(text.encode("utf-8")).hexdigest()


def encode_contents(contents: Sequence[types.Content], *, model: str,
                    provider: str = "gemini") -> bytes:
    dumped: list[Any] = []
    for content in contents:
        if not isinstance(content, types.Content):
            raise ContinuationError("only complete types.Content turns are stored")
        for part in content.parts or ():
            signature = part.thought_signature
            if signature is not None and any(f in signature for f in _FORBIDDEN_BYTES):
                raise ContinuationError("refusing to store a fabricated thought signature")
        dumped.append(content.model_dump(mode="json", exclude_none=True))
    payload = {"format": FORMAT, "provider": provider, "model": normalize_model(model),
               "sdk_major": "1", "contents": dumped, "digest": _digest(dumped)}
    data = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")
    if len(data) > MAX_BYTES:
        raise ContinuationError("continuation too large to store")
    return data


def decode_contents(data: bytes, *, model: str, provider: str = "gemini") -> list[types.Content]:
    if len(data) > MAX_BYTES:
        raise ContinuationError("continuation too large")
    try:
        payload = json.loads(data)
    except (ValueError, UnicodeDecodeError):
        raise ContinuationError("continuation is not JSON") from None
    if not isinstance(payload, dict) or payload.get("format") != FORMAT:
        raise ContinuationError("unsupported continuation format")
    if payload.get("provider") != provider or payload.get("model") != normalize_model(model):
        raise ContinuationMismatch("the continuation belongs to another provider or model")
    dumped = payload.get("contents")
    if not isinstance(dumped, list):
        raise ContinuationError("continuation contents must be a list")
    if payload.get("digest") != _digest(dumped):
        raise ContinuationError("continuation digest mismatch")
    try:
        contents = [types.Content.model_validate(item) for item in dumped]
    except Exception:
        raise ContinuationError("continuation contents don't match the SDK schema") from None
    # Byte-exact: re-encoding must give the stored representation back.
    if [c.model_dump(mode="json", exclude_none=True) for c in contents] != dumped:
        raise ContinuationError("continuation did not round-trip exactly")
    return contents


def pending_calls(contents: Sequence[types.Content]) -> list[str]:
    """Function calls of the last model turn that have no response yet, in order."""
    for index in range(len(contents) - 1, -1, -1):
        content = contents[index]
        if content.role != "model":
            continue
        calls = [part.function_call.name or "" for part in content.parts or ()
                 if part.function_call is not None]
        if not calls:
            return []
        answered: list[str] = []
        for later in contents[index + 1:]:
            answered += [part.function_response.name or "" for part in later.parts or ()
                         if part.function_response is not None]
        remaining = list(calls)
        for name in answered:
            if name in remaining:
                remaining.remove(name)
        return remaining
    return []


class GeminiContinuationCodec:
    """``core/knowledge/task_state.ContinuationCodec`` for Gemini Contents."""

    format: Final = FORMAT

    def encode(self, history: list[Any], *, model: str) -> bytes:
        return encode_contents(history, model=model)

    def decode(self, data: bytes, *, model: str) -> list[Any]:
        return list(decode_contents(data, model=model))

    def pending_calls(self, history: list[Any]) -> list[str]:
        return pending_calls(history)
