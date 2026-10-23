"""A FAILED computer-use session must not loop the user through approvals.

Observed on device: the user approved, the session failed immediately, the
model was told ``ok: false`` and called ``computer_use`` again — so the user was
asked to approve again, and again. After one failure in a request, further
``computer_use`` calls are refused without a prompt and the model is told to
report the error instead.
"""

from __future__ import annotations

from types import SimpleNamespace

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.core.handlers.infrastructure import InfrastructureHandlers
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    TASK,
    _approval_prompt,
    _start,
    _status_complete,
    _stop,
    _wait_until,
    anyio_backend,  # noqa: F401
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    server_harness,  # noqa: F401
)


class _RetryingComputerUseClient:
    """Model that keeps calling computer_use after a failure (up to 3 times)."""

    calls = 0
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
        type(self).calls += 1
        return {"function_call": {"name": "computer_use", "args": {"task": TASK}}}

    def send_continuation(self, **kwargs: object) -> dict[str, object]:
        type(self).continuation_contents.append(list(kwargs.get("contents") or []))
        if type(self).calls < 3:
            type(self).calls += 1
            return {"function_call": {"name": "computer_use", "args": {"task": TASK}}}
        return {"text": "I couldn't operate the computer."}


def _cu_responses() -> list[dict]:
    out: list[dict] = []
    for contents in _RetryingComputerUseClient.continuation_contents[-1:]:
        for content in contents:
            for part in content.parts or []:
                fr = getattr(part, "function_response", None)
                if fr is not None and fr.name == "computer_use":
                    out.append(dict(fr.response or {}))
    return out


@pytest.fixture
def harness(server_harness, monkeypatch):  # noqa: F811
    _RetryingComputerUseClient.calls = 0
    _RetryingComputerUseClient.continuation_contents = []
    monkeypatch.setattr(main_module, "GeminiClient", _RetryingComputerUseClient)

    async def failing_session(
        self, *, task, client, envelope_request_id, require_in_flight=True, model=None,
        deep_think=False,
    ):
        server_harness.launches.append({"task": task, "envelope": envelope_request_id})
        return {"ok": False, "output": "capture_failed: permissions_missing", "steps": 0}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", failing_session)
    return server_harness


@pytest.mark.anyio
async def test_failed_session_is_not_reprompted_or_relaunched(harness) -> None:
    run_task, server, client, session_id = await _start(harness)
    try:
        rid = "req-cu-fail"
        await server.handlers["prompt"](
            IncomingRequest(
                id=rid, method="prompt",
                params={"prompt": "use my computer", "session_id": session_id},
            ),
            client,
        )
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="first prompt")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c1", method="tool.confirm",
                            params={"request_id": rid, "approved": True}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), timeout=10.0, what="complete")

        prompts = [
            m for m in client.sent
            if (m.get("system") or {}).get("action") == "approval_request"
        ]
        assert len(prompts) == 1, "the user was asked to approve again after a failure"
        assert len(harness.launches) == 1, "a failed session was relaunched"

        later = _cu_responses()
        assert later and later[-1]["ok"] is False
        assert "permissions_missing" in later[-1]["output"]  # the real reason reaches the model
    finally:
        await _stop(run_task)
