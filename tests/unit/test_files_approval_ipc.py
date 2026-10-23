"""Real server composition: exact-plan owner consent precedes file mutation."""

import pytest

from agent_host import main as main_module
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_computer_use_task_approval import (
    _Client,
    _ComputerUseCallingClient,
    _start,
    _status_complete,
    _stop,
    _stub_plan_mode_nlp_classifier,  # noqa: F401
    _wait_until,
    server_harness,  # noqa: F401
)


@pytest.mark.asyncio
@pytest.mark.parametrize("approved", [True, False])
async def test_files_approval_precedes_mutation_on_real_server(
    server_harness,  # noqa: F811
    monkeypatch,
    approved,  # noqa: F811
):
    root = server_harness.config.allowed_roots[0]
    root.mkdir(parents=True, exist_ok=True)
    source, target = root / "source.txt", root / "moved.txt"
    source.write_text("owner data")

    class FilesClient(_ComputerUseCallingClient):
        def send_prompt_with_tools(self, **kwargs):
            return {
                "function_call": {
                    "name": "files",
                    "args": {
                        "action": "propose",
                        "ops": [{"op": "move", "from": str(source), "to": str(target)}],
                    },
                }
            }

        def send_continuation(self, **kwargs):
            for content in reversed(kwargs["contents"]):
                for part in content.parts or []:
                    response = part.function_response
                    if response and response.name == "files":
                        plan_id = response.response.get("output", {}).get("plan_id")
                        if plan_id:
                            return {
                                "function_call": {
                                    "name": "files",
                                    "args": {"action": "apply", "plan_id": plan_id},
                                }
                            }
            return {"text": "No changes applied."}

    monkeypatch.setattr(main_module, "GeminiClient", FilesClient)
    run_task, server, client, session_id = await _start(server_harness)
    rid = "files-real-approval"

    def approval():
        return next(
            (
                m["tool"]
                for m in client.sent
                if m.get("id") == rid and m.get("tool", {}).get("arguments", {}).get("approval_id")
            ),
            None,
        )

    try:
        await server.handlers["prompt"](
            IncomingRequest(
                id=rid, method="prompt", params={"session_id": session_id, "prompt": "Move my file"}
            ),
            client,
        )
        await _wait_until(lambda: approval() is not None, what="files approval")
        card = approval()
        assert source.exists() and not target.exists()
        assert str(source) in card["arguments"]["detail"]
        assert str(target) in card["arguments"]["detail"]
        assert not any(
            m.get("tool", {}).get("status") == "executing"
            and m["tool"].get("arguments", {}).get("action") == "apply"
            for m in client.sent
        )
        # Another connection cannot answer the owner's pending card.
        await server.handlers["tool.confirm"](
            IncomingRequest(
                id="foreign-answer",
                method="tool.confirm",
                params={"request_id": card["arguments"]["approval_id"], "approved": True},
            ),
            _Client(),
        )
        assert source.exists() and not target.exists()
        await server.handlers["tool.confirm"](
            IncomingRequest(
                id="owner-answer",
                method="tool.confirm",
                params={"request_id": card["arguments"]["approval_id"], "approved": approved},
            ),
            client,
        )
        await _wait_until(lambda: _status_complete(client, rid), what="files completion")
        assert target.exists() is approved
        assert source.exists() is not approved
        if approved:
            assert target.read_text() == "owner data"
    finally:
        await _stop(run_task)
