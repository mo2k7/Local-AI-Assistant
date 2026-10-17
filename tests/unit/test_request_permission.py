# tests/unit/test_request_permission.py
"""``request_permission`` is answered by the Mac backend (REAL server wiring).

The system prompt tells the model to call ``request_permission`` before any
T1+ tool. Before this handler existed, Mac clients got "Unsupported tool" for
every attestation. Now: hard-gated tools (apply_ops, computer_use) are
acknowledged without a prompt (they confirm at execution), T0 tools need
nothing, and anything else asks the user once per session per tool over the
existing ``tool.confirm`` channel. Fails closed on denial and timeout.
"""

from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _FakeServer,
    _ReloadManager,
    _stop,
    _wait_until,
    _status_complete,
    _start,
    server_harness,  # noqa: F401  (fixture re-export)
    anyio_backend,  # noqa: F401
    _stub_plan_mode_nlp_classifier,  # noqa: F401
)


def _attestation(tool: str) -> dict[str, object]:
    return {
        "tool": tool,
        "action": "Create",
        "resource": {"kind": "note", "value": "inbox"},
        "purpose": "Save the shopping list you dictated so you can find it later.",
        "consequence": "The list will not be saved anywhere.",
        "scope": "session",
    }


class _PermissionCallingClient:
    """Fake GeminiClient: each prompt's first turn calls request_permission for
    ``target``; the continuation answers in text and records what it was told."""

    target = "manage_notes"
    continuation_contents: list[list[types.Content]] = []

    def __init__(self, **kwargs: object) -> None:
        self.model_name = kwargs.get("model_name") or "gemini-test"
        self._client = SimpleNamespace(
            models=SimpleNamespace(
                embed_content=lambda **_k: SimpleNamespace(
                    embeddings=[SimpleNamespace(values=[0.1] * 8)]
                )
            )
        )

    def resolve_text_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    def resolve_image_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    @staticmethod
    def _supports_native_deep_think(model_name: str) -> bool:
        return False

    def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, object]:
        return {
            "function_call": {
                "name": "request_permission",
                "args": _attestation(type(self).target),
            }
        }

    def send_continuation(self, **kwargs: object) -> dict[str, object]:
        type(self).continuation_contents.append(list(kwargs.get("contents") or []))
        return {"text": "Done."}


def _permission_responses() -> list[dict]:
    out: list[dict] = []
    for contents in _PermissionCallingClient.continuation_contents:
        for content in contents:
            for part in content.parts or []:
                fr = getattr(part, "function_response", None)
                if fr is not None and fr.name == "request_permission":
                    out.append(dict(fr.response or {}))
    return out


def _pending_card(client, request_id: str) -> bool:
    return any(
        m.get("id") == request_id
        and m.get("type") == "tool_call"
        and (m.get("tool") or {}).get("name") == "request_permission"
        and (m.get("tool") or {}).get("status") == "pending"
        for m in client.sent
    )


def _awaiting(client, request_id: str) -> bool:
    return any(
        m.get("id") == request_id and m.get("status") == "awaiting_approval" for m in client.sent
    )


@pytest.fixture
def harness(server_harness, monkeypatch):  # noqa: F811
    _PermissionCallingClient.target = "manage_notes"
    _PermissionCallingClient.continuation_contents = []
    monkeypatch.setattr(main_module, "GeminiClient", _PermissionCallingClient)
    return server_harness


async def _prompt(server, client, session_id: str, request_id: str) -> None:
    await server.handlers["prompt"](
        IncomingRequest(
            id=request_id,
            method="prompt",
            params={"prompt": "save my shopping list as a note", "session_id": session_id},
        ),
        client,
    )


async def _confirm(server, client, request_id: str, approved: bool) -> None:
    await server.handlers["tool.confirm"](
        IncomingRequest(
            id=f"c-{request_id}",
            method="tool.confirm",
            params={"request_id": request_id, "approved": approved},
        ),
        client,
    )


@pytest.mark.anyio
async def test_t1_tool_asks_once_then_is_remembered_for_the_session(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        await _prompt(server, client, session_id, "req-p1")
        await _wait_until(lambda: _pending_card(client, "req-p1"), what="permission prompt")
        assert _awaiting(client, "req-p1")
        assert not _status_complete(client, "req-p1")  # blocked on the user
        await _confirm(server, client, "req-p1", True)
        await _wait_until(lambda: _status_complete(client, "req-p1"), what="request complete")
        assert _permission_responses()[-1]["granted"] is True

        # Same session, same tool: no second prompt.
        client.sent.clear()
        await _prompt(server, client, session_id, "req-p2")
        await _wait_until(lambda: _status_complete(client, "req-p2"), what="second request")
        assert not _awaiting(client, "req-p2")
        assert _permission_responses()[-1]["granted"] is True
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_denied_permission_is_not_granted_and_not_remembered(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        await _prompt(server, client, session_id, "req-d1")
        await _wait_until(lambda: _pending_card(client, "req-d1"), what="permission prompt")
        await _confirm(server, client, "req-d1", False)
        await _wait_until(lambda: _status_complete(client, "req-d1"), what="request complete")
        denied = _permission_responses()[-1]
        assert denied["granted"] is False and denied["reason"] == "denied"

        # A denial is not cached: the next request asks again.
        client.sent.clear()
        await _prompt(server, client, session_id, "req-d2")
        await _wait_until(lambda: _pending_card(client, "req-d2"), what="re-prompt")
        await _confirm(server, client, "req-d2", False)
        await _wait_until(lambda: _status_complete(client, "req-d2"), what="second request")
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_permission_timeout_fails_closed(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        infra = server.handlers["prompt"].__self__
        infra._orchestrator._confirmation_timeout_seconds = 0.2
        await _prompt(server, client, session_id, "req-t1")
        await _wait_until(lambda: _status_complete(client, "req-t1"), what="request complete")
        timed_out = _permission_responses()[-1]
        assert timed_out["granted"] is False and timed_out["reason"] == "timeout"
        assert infra._pending_tool_confirmations == {}
    finally:
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize("target", ["apply_ops", "computer_use", "search_files"])
async def test_hard_gated_and_t0_tools_do_not_prompt(harness, target: str) -> None:
    _PermissionCallingClient.target = target
    run_task, server, client, session_id = await _start(harness)
    try:
        await _prompt(server, client, session_id, f"req-{target}")
        await _wait_until(lambda: _status_complete(client, f"req-{target}"), what="complete")
        assert not _awaiting(client, f"req-{target}")
        assert _permission_responses()[-1]["granted"] is True
    finally:
        await _stop(run_task)


def test_harness_symbols_still_exist() -> None:
    # Guard against the shared harness module being refactored away silently.
    assert _FakeServer and _ReloadManager and asyncio and json
