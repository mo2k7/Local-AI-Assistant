"""Native Gemini continuation: complete Contents with thought signatures survive storage
byte-exactly, are stamped with their model, and are never fabricated (spec §7, §23B)."""

from __future__ import annotations

import json
import re
from pathlib import Path

import pytest
from google.genai import types

from agent_host.adapters.llm.gemini_capabilities import (
    GEMINI_CAPABILITIES, UNSUPPORTED_PROVIDERS, capabilities_for,
)
from agent_host.adapters.llm.gemini_continuation import (
    FORBIDDEN_SIGNATURES, ContinuationError, ContinuationMismatch, decode_contents,
    encode_contents, pending_calls,
)
from agent_host.contracts.types.provider import ContinuationFormat, Support

SIG_A = bytes(range(200)) + b"\x00\xff"
SIG_B = b"\x10" * 64


def _history() -> list[types.Content]:
    return [
        types.Content(role="user", parts=[types.Part.from_text(text="Sort my invoices")]),
        types.Content(role="model", parts=[
            types.Part(text="Looking first.", thought=True),
            # Parallel calls: only the first carries the signature (Google's documented shape).
            types.Part(function_call=types.FunctionCall(name="files", args={"action": "find"}),
                       thought_signature=SIG_A),
            types.Part(function_call=types.FunctionCall(name="shell", args={"command": "ls"})),
        ]),
        types.Content(role="user", parts=[
            types.Part(function_response=types.FunctionResponse(name="files",
                                                                response={"ok": True})),
            types.Part(function_response=types.FunctionResponse(name="shell",
                                                                response={"exit": 0})),
        ]),
        types.Content(role="model", parts=[types.Part(text="Done.", thought_signature=SIG_B)]),
    ]


def test_round_trip_preserves_every_part_and_signature_exactly():
    history = _history()
    data = encode_contents(history, model="gemini-3.6-flash")
    back = decode_contents(data, model="gemini-3.6-flash")
    assert [c.model_dump(exclude_none=True) for c in back] == \
        [c.model_dump(exclude_none=True) for c in history]
    assert back[1].parts[1].thought_signature == SIG_A
    assert back[1].parts[2].thought_signature is None        # never added to a parallel call
    assert back[3].parts[0].thought_signature == SIG_B       # text-only signature kept
    assert back[1].parts[0].thought is True                  # thought parts not flattened


def test_streaming_and_nonstreaming_turns_share_one_format():
    # A streamed turn may carry its signature in an empty-text part (Google's docs).
    streamed = [types.Content(role="model", parts=[types.Part(text="Answer"),
                                                    types.Part(text="", thought_signature=SIG_B)])]
    back = decode_contents(encode_contents(streamed, model="gemini-3.1-pro-preview"),
                           model="gemini-3.1-pro-preview")
    assert back[0].parts[1].text == "" and back[0].parts[1].thought_signature == SIG_B


def test_model_or_provider_change_starts_a_new_continuation():
    data = encode_contents(_history(), model="gemini-3.6-flash")
    with pytest.raises(ContinuationMismatch):
        decode_contents(data, model="gemini-3.8-flash")
    with pytest.raises(ContinuationMismatch):
        decode_contents(data, model="gemini-3.6-flash", provider="openai")
    # The "models/" prefix and case are the same model, not a change.
    assert decode_contents(data, model="models/Gemini-3.6-Flash")


@pytest.mark.parametrize("mutate", [
    lambda d: {**d, "format": "openai.responses.v1"},
    lambda d: {**d, "contents": "not a list"},
    lambda d: {**d, "contents": [{"role": "model", "parts": [{"bogus_field": 1}]}]},
    lambda d: {**d, "digest": "sha256:0"},
])
def test_unsupported_or_tampered_formats_fail_explicitly(mutate):
    payload = json.loads(encode_contents(_history(), model="gemini-3.6-flash"))
    with pytest.raises(ContinuationError):
        decode_contents(json.dumps(mutate(payload)).encode(), model="gemini-3.6-flash")


def test_fabricated_signatures_are_refused_on_encode():
    for dummy in FORBIDDEN_SIGNATURES:
        forged = [types.Content(role="model", parts=[types.Part(
            function_call=types.FunctionCall(name="files", args={}),
            thought_signature=dummy.encode())])]
        with pytest.raises(ContinuationError, match="fabricated"):
            encode_contents(forged, model="gemini-3.6-flash")


def test_no_code_path_produces_a_dummy_signature():
    root = Path(__file__).resolve().parents[3] / "agent_host"
    allowed = {root / "adapters" / "llm" / "gemini_continuation.py"}
    pattern = re.compile("|".join(re.escape(s) for s in FORBIDDEN_SIGNATURES))
    offenders = [p for p in root.rglob("*.py") if p not in allowed and pattern.search(p.read_text())]
    assert offenders == []


def test_pending_calls_finds_calls_without_responses():
    history = _history()[:2]   # the model asked for two tools; no responses recorded yet
    assert pending_calls(history) == ["files", "shell"]
    assert pending_calls(_history()) == []


def test_capabilities_are_explicit_and_dated():
    caps = capabilities_for("gemini", "gemini-3.6-flash-001")
    assert caps.supported and caps.continuation_format == ContinuationFormat.GEMINI_CONTENTS
    assert caps.signatures_validated_on == "current_turn"
    assert caps.native_compaction == Support.UNSUPPORTED
    assert caps.implicit_caching == Support.SUPPORTED and caps.implicit_cache_min_tokens == 4096
    assert caps.response_recovery == Support.UNSUPPORTED and caps.idempotency == Support.UNSUPPORTED
    assert caps.service_tiers == ("standard",)
    assert all(doc.verified_on.isoformat() == "2026-10-27" for doc in caps.docs)
    assert capabilities_for("gemini", "gemini-2.5-flash").implicit_cache_min_tokens == 2048
    argon = capabilities_for("gemini", "gemini-4-argon")
    assert argon.explicit_caching == Support.UNSUPPORTED
    assert argon.reasoning_config == "thinking_level"
    assert capabilities_for("gemini", "gemini-2.5-pro").reasoning_config == "thinking_budget"
    assert len({c.model_prefix for c in GEMINI_CAPABILITIES}) == len(GEMINI_CAPABILITIES)


def test_unknown_models_and_other_providers_are_not_claimed():
    unknown = capabilities_for("gemini", "gemini-9-ultra")
    assert unknown.supported and unknown.implicit_caching == Support.UNKNOWN
    for provider in ("openai", "anthropic"):
        caps = capabilities_for(provider, "anything")
        assert caps.supported is False and caps.continuation_format == ContinuationFormat.NONE
        assert caps in UNSUPPORTED_PROVIDERS
