"""Gemini adapter for structural compaction (Session 7, ADR-0005).

A completed ``function_response`` payload is swapped for a stub that names its exact archived
copy; the part keeps its name and id, so every call stays paired with a response after all calls
of its turn (Google's rule). Model turns, thought parts and signatures are never touched, user
text is never touched, and a result carrying an ``undo_token`` or approval reference stays
verbatim (a rewind reads those from the history).
"""

from __future__ import annotations

import copy
import json
from typing import Any, Final

from google.genai import types

from agent_host.adapters.llm.gemini_continuation import pending_calls
from agent_host.contracts.types.memory_arch import EvidenceRef, ValidationCheck
from agent_host.core.context.compaction import HistoryView, PartView

STUB_KEY: Final = "archived_result"
_REFERENCE_KEYS: Final = ("undo_token", "plan_id", "approval_id", "ticket")


def _tokens(part: types.Part) -> int:
    return max(1, len(part.model_dump_json(exclude_none=True)) // 4)


def _kind(part: types.Part) -> str:
    if part.function_call is not None:
        return "function_call"
    if part.function_response is not None:
        return "function_response"
    if part.thought:
        return "thought"
    if part.text is not None:
        return "text"
    return "other"


def _holds_reference(value: Any, depth: int = 0) -> bool:
    if depth > 8:
        return True                      # too deep to inspect: keep it verbatim
    if isinstance(value, dict):
        if any(key in value for key in _REFERENCE_KEYS):
            return True
        return any(_holds_reference(v, depth + 1) for v in value.values())
    if isinstance(value, list):
        return any(_holds_reference(v, depth + 1) for v in value)
    return False


def _shape(response: Any) -> dict[str, Any]:
    """A deterministic description of what was archived (keys, counts, size), no content."""
    shape: dict[str, Any] = {"chars": len(json.dumps(response, default=str))}
    if isinstance(response, dict):
        shape["keys"] = sorted(response)[:20]
        output = response.get("output")
        if isinstance(output, list):
            shape["items"] = len(output)
        elif isinstance(output, dict):
            shape["output_keys"] = sorted(output)[:20]
        if "ok" in response:
            shape["ok"] = bool(response["ok"])
    return shape


class GeminiNativeHistory:
    """``core/context/compaction.NativeHistory`` for ``types.Content`` lists."""

    def view(self, history: list[Any]) -> HistoryView:
        parts: list[PartView] = []
        for turn, content in enumerate(history):
            for index, part in enumerate(content.parts or ()):
                response = part.function_response
                payload = response.response if response is not None else None
                parts.append(PartView(
                    turn=turn, index=index, kind=_kind(part), role=content.role or "user",
                    name=(part.function_call.name if part.function_call is not None
                          else response.name if response is not None else "") or "",
                    tokens=_tokens(part),
                    archived=isinstance(payload, dict) and STUB_KEY in payload,
                    holds_reference=payload is not None and _holds_reference(payload)))
        return HistoryView(parts=tuple(parts), turns=len(history),
                           pending_calls=tuple(pending_calls(history)))

    def payload_bytes(self, history: list[Any], turn: int, index: int) -> bytes:
        part = (history[turn].parts or [])[index]
        if part.function_response is None:
            raise ValueError("only tool results are archived")
        return part.function_response.model_dump_json(exclude_none=True).encode("utf-8")

    def with_stubs(self, history: list[Any], stubs: dict[tuple[int, int], EvidenceRef]
                   ) -> list[Any]:
        out: list[Any] = []
        for turn, content in enumerate(history):
            if not any(t == turn for t, _ in stubs):
                out.append(content)                # untouched turns are the same objects
                continue
            parts = []
            for index, part in enumerate(content.parts or ()):
                ref = stubs.get((turn, index))
                if ref is None:
                    parts.append(part)
                    continue
                original = part.function_response
                assert original is not None
                parts.append(types.Part(function_response=types.FunctionResponse(
                    id=original.id, name=original.name,
                    response={STUB_KEY: ref.evidence_id, "shape": _shape(original.response),
                              "note": "This finished result is stored exactly. If you need it "
                                      "again, call artifact action=read_archived with this "
                                      "id."})))
            out.append(types.Content(role=content.role, parts=parts))
        return out

    def validate(self, before: list[Any], after: list[Any],
                 changed: set[tuple[int, int]]) -> list[ValidationCheck]:
        checks = [ValidationCheck("turn_structure", len(before) == len(after) and all(
            b.role == a.role and len(b.parts or ()) == len(a.parts or ())
            for b, a in zip(before, after)))]
        identical = paired = model_same = True
        for turn, (b, a) in enumerate(zip(before, after)):
            for index, (bp, ap) in enumerate(zip(b.parts or (), a.parts or ())):
                if (turn, index) in changed:
                    br, ar = bp.function_response, ap.function_response
                    paired &= (br is not None and ar is not None and br.name == ar.name
                               and br.id == ar.id and b.role == "user")
                    continue
                same = bp.model_dump(exclude_none=True) == ap.model_dump(exclude_none=True)
                identical &= same
                if b.role == "model":
                    model_same &= same
        checks += [ValidationCheck("unchanged_parts_identical", identical),
                   ValidationCheck("responses_still_paired", paired),
                   ValidationCheck("model_turns_and_signatures_identical", model_same),
                   ValidationCheck("no_pending_calls", not pending_calls(after))]
        return checks

    def rehydrate(self, history: list[Any], payloads: dict[str, bytes]) -> list[Any]:
        """The exact originals back in place of their stubs (rollback or recovery)."""
        out = []
        for content in history:
            parts = []
            for part in content.parts or ():
                response = part.function_response
                ref = response.response.get(STUB_KEY) if response is not None and isinstance(
                    response.response, dict) else None
                if isinstance(ref, str) and ref in payloads:
                    parts.append(types.Part(function_response=types.FunctionResponse
                                            .model_validate_json(payloads[ref])))
                else:
                    parts.append(part)
            out.append(types.Content(role=content.role, parts=parts))
        return out


def deep_copy_history(history: list[Any]) -> list[Any]:
    return copy.deepcopy(history)
