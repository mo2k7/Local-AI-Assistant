"""An outputless shell action remains identifiable after model interruption."""

import json

import pytest

from agent_host import main as main_module
from agent_host.contracts.types.result import Success
from agent_host.ipc.protocol import IncomingRequest
from agent_host.memory.manager import MemoryManager
from agent_host.memory.types import MemoryMode
from tests.unit.test_shell_end_to_end import (
    _ScriptedModel, _call, _complete, _prompt, _start, _stop, _wait_until,
    harness as _shell_harness,
)


@pytest.fixture
def harness(monkeypatch, tmp_path):
    monkeypatch.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
    return _shell_harness.__wrapped__(monkeypatch, tmp_path)


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.mark.anyio
@pytest.mark.parametrize("action", ["run", "run_many"])
async def test_outputless_shell_checkpoint_keeps_requested_action_after_restart(
    harness, monkeypatch, action,
):
    command = "mkdir -p launch-review-fixture"
    arguments = {"action": action}
    arguments["command" if action == "run" else "commands"] = (
        command if action == "run" else [command, "touch launch-review-fixture/checklist.md"]
    )
    _ScriptedModel.script = [_call(arguments)]

    def interrupted(*_args, **_kwargs):
        raise RuntimeError("Controlled failure after successful action")

    monkeypatch.setattr(_ScriptedModel, "send_continuation", interrupted)
    run_task, server, client, sid = await _start(harness)
    executed = []

    class OutputlessShell:
        async def execute(self, args, **_kwargs):
            executed.append(args)
            return Success({"ok": True, "output": "", "cwd": str(harness.home / "proj")})

    try:
        orchestrator = server.handlers["prompt"].__self__._orchestrator
        orchestrator._async_plugins["shell"] = OutputlessShell()
        await server.handlers["session.set_mode"](IncomingRequest(
            id="retain", method="session.set_mode",
            params={"session_id": sid, "memory_mode": "ephemeral"},
        ), client)
        await _prompt(server, client, sid, "outputless", memory_mode="ephemeral")
        await _wait_until(lambda: _complete(client, "outputless"), timeout=5, what="interruption")
        assert executed == [arguments]
        restarted = MemoryManager(harness.config.memory_root)
        context = restarted.prepare_prompt_context(
            session_id=sid, memory_mode=MemoryMode.EPHEMERAL,
            prompt="What action completed before the model error?",
        ).augmented_prompt
        assert command in context
        assert "ok=True" in context
        assert str(harness.home / "proj") in context
        if action == "run_many":
            assert "touch launch-review-fixture/checklist.md" in context
        # The new checkpoint lives in the encrypted memory database. Existing
        # retained RPC outbox payloads are a separate transport store.
        for suffix in ("", "-wal", "-shm"):
            path = restarted.store.db_path.with_name(restarted.store.db_path.name + suffix)
            if path.is_file():
                assert command.encode() not in path.read_bytes()
    finally:
        await _stop(run_task)


def test_command_checkpoint_redacts_credentials_before_persistence(tmp_path):
    manager = MemoryManager(tmp_path / "memory")
    session = manager.create_session(memory_mode=MemoryMode.EPHEMERAL)
    secret = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"
    manager.record_progress(
        session_id=session.session_id, memory_mode=MemoryMode.EPHEMERAL,
        request_id="secret", event_id="tool:1",
        content='shell: requested={"command":"echo ' + secret + '"}; ok=True; output=',
    )
    assert secret not in json.dumps(manager.store.list_progress(session.session_id))
