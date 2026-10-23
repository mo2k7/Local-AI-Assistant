"""After the user approves computer_use, the UI must show it as running.

Observed on device: the tool card stayed "Queued" (PENDING) and the status
bar on "Awaiting approval" for the whole session, so an approved, running
task looked stuck. The backend must send an EXECUTING tool card and a
calling-tool status before the session starts.
"""

from __future__ import annotations

import pytest

from agent_host.core.handlers.infrastructure import InfrastructureHandlers
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (  # shared harness
    _approval_prompt,
    _prompt,
    _start,
    _status_complete,
    _stop,
    _wait_until,
    anyio_backend,  # noqa: F401
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    server_harness,  # noqa: F401
)


@pytest.mark.anyio
async def test_approved_computer_use_is_shown_as_running(server_harness, monkeypatch) -> None:  # noqa: F811
    sent_before_launch: list[dict] = []

    async def recording_session(
        self, *, task, client, envelope_request_id, require_in_flight=True, model=None,
        deep_think=False,
    ):
        sent_before_launch.extend(client.sent)  # snapshot of what the UI had seen
        return {"ok": True, "output": "done", "steps": 1}

    monkeypatch.setattr(InfrastructureHandlers, "run_computer_session", recording_session)
    run_task, server, client, session_id = await _start(server_harness)
    try:
        rid = "req-cu-progress"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _approval_prompt(client, rid) is not None, what="approval prompt")
        await server.handlers["tool.confirm"](
            IncomingRequest(id="c1", method="tool.confirm",
                            params={"request_id": rid, "approved": True}),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="complete")

        approval_idx = max(
            i for i, m in enumerate(sent_before_launch)
            if (m.get("system") or {}).get("action") == "approval_resolved"
        )
        after = sent_before_launch[approval_idx:]
        assert any(
            m.get("type") == "tool_call"
            and (m.get("tool") or {}).get("name") == "computer_use"
            and (m.get("tool") or {}).get("status") == "executing"
            for m in after
        ), "no EXECUTING card after approval — the UI keeps showing 'Queued'"
        assert any(
            m.get("type") == "status" and m.get("status") == "calling_tool" for m in after
        ), "status bar left on 'Awaiting approval' while the session runs"
    finally:
        await _stop(run_task)
