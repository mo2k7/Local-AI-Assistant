"""Every batch is preflighted as a whole and revalidated before each execution."""

from __future__ import annotations

import asyncio
import json
from collections import Counter
from pathlib import Path

import jsonschema
import pytest

from agent_host.adapters.tools.shell.classifier import classify
from tests.unit.test_shell_tool import _stub, h as _shell_harness_fixture

h = _shell_harness_fixture


@pytest.mark.asyncio
async def test_one_risky_command_refuses_whole_batch_even_if_always_allowed(h) -> None:
    h.store.add("rm notes.txt")
    result = await h.call({"action": "run_many", "commands": ["pwd", "rm notes.txt", "ls"]})
    assert result["ok"] is False and "rm notes.txt" in result["output"]
    assert h.app.runs == [] and h.approver.requests == []


@pytest.mark.asyncio
async def test_batch_is_ordered_with_unique_ids_and_normal_audit_pairs(h) -> None:
    commands = ["pwd", "ls -a", "cat notes.txt", "wc -l notes.txt"]
    result = await h.call({"action": "run_many", "commands": commands})
    assert result["ok"] is True and len(result["results"]) == len(commands)
    assert [r["command"] for r in h.app.runs] == commands
    ids = [r["run_id"] for r in result["results"]]
    assert len(set(ids)) == len(commands)
    assert ids == [r["run_id"] for r in h.app.runs]
    assert h.approver.requests == []
    assert Counter((d["run_id"], d["phase"]) for _, d in h.audit) == Counter(
        (run_id, phase) for run_id in ids for phase in ("decision", "done")
    )
    assert all("command" not in d and "output" not in d for _, d in h.audit)


@pytest.mark.asyncio
async def test_batch_preflight_tracks_cd_before_sensitive_relative_read(h) -> None:
    private = h.home / ".ssh"
    private.mkdir()
    (private / "id_ed25519").write_text("FAKE PRIVATE MATERIAL")
    result = await h.call({"action": "run_many", "commands": ["cd ..", "cat .ssh/id_ed25519"]})
    assert result["ok"] is False and "cat .ssh/id_ed25519" in result["output"]
    assert h.app.runs == []


@pytest.mark.asyncio
async def test_batch_executes_cd_once_and_uses_reported_cwd_for_next_command(h) -> None:
    nested = h.proj / "nested"
    nested.mkdir()
    answer = h.app._answer

    def update(run_id):
        if h.app.runs[-1]["command"] == "cd nested":
            h.app.done["cwd"] = str(nested)
        answer(run_id)

    h.app._answer = update
    result = await h.call({"action": "run_many", "commands": ["cd nested", "pwd"]})
    assert result["ok"] is True
    assert [r["command"] for r in h.app.runs] == ["cd nested", "pwd"]
    assert h.app.runs[1]["cwd"] == str(nested)


@pytest.mark.asyncio
async def test_revalidation_cannot_turn_batch_into_approval_fallback(h) -> None:
    def changing(command, **kwargs):
        if h.app.runs and command == "cat notes.txt":
            return _stub(read_only=False, reasons=("changed while batch ran",))
        return classify(command, **kwargs)

    h.plugin.configure(classify_fn=changing)
    result = await h.call({"action": "run_many", "commands": ["pwd", "cat notes.txt"]})
    assert result["ok"] is False
    assert len(h.app.runs) == 1 and h.approver.requests == []
    assert result["results"][1]["ok"] is False


@pytest.mark.asyncio
async def test_unknown_path_refuses_before_any_command(h) -> None:
    h.client.existing_session("chat-1").path = None
    result = await h.call({"action": "run_many", "commands": ["pwd", "ls"]})
    assert result["ok"] is False and not h.app.runs


@pytest.mark.asyncio
async def test_owner_stop_does_not_start_the_rest_of_a_batch(h) -> None:
    h.app.done = {"stopped": True, "exit_code": -15}
    result = await h.call({"action": "run_many", "commands": ["pwd", "ls"]})
    assert result["ok"] is False and len(h.app.runs) == 1
    assert len(result["results"]) == 2 and result["results"][1]["ok"] is False
    assert "not run" in result["results"][1]["output"].lower()


@pytest.mark.asyncio
async def test_batch_holds_session_lock_against_another_run(h) -> None:
    entered, release = asyncio.Event(), asyncio.Event()
    send = h.app.send_event

    async def paused_send(action, payload):
        result = await send(action, payload)
        if len(h.app.runs) == 1:
            entered.set()
            await release.wait()
        return result

    h.app.send_event = paused_send
    batch = asyncio.create_task(h.call({"action": "run_many", "commands": ["pwd", "ls"]}))
    await asyncio.wait_for(entered.wait(), 1)
    another = asyncio.create_task(h.run("cat notes.txt"))
    await asyncio.sleep(0)
    assert len(h.app.runs) == 1 and not another.done()
    release.set()
    assert (await batch)["ok"] and (await another)["ok"]
    assert [r["command"] for r in h.app.runs] == ["pwd", "ls", "cat notes.txt"]


@pytest.mark.asyncio
@pytest.mark.parametrize("closure", ["end", "disconnect", "replace"])
async def test_closed_or_replaced_session_cannot_start_rest_of_batch(h, closure) -> None:
    entered, release = asyncio.Event(), asyncio.Event()
    send = h.app.send_event

    async def paused_send(action, payload):
        result = await send(action, payload)
        if len(h.app.runs) == 1:
            await asyncio.sleep(0)  # Deliver the first done before the chat closes.
            entered.set()
            await release.wait()
        return result

    h.app.send_event = paused_send
    batch = asyncio.create_task(h.call({"action": "run_many", "commands": ["pwd", "ls"]}))
    await asyncio.wait_for(entered.wait(), 1)
    if closure == "end":
        await h.client.end_session("chat-1")
    elif closure == "disconnect":
        h.client.forget_client("app-1")
    else:
        h.client.session("chat-1", "replacement-app")
    release.set()
    result = await batch
    assert len(h.app.runs) == 1
    assert result["ok"] is False and result["results"][1]["ok"] is False


@pytest.mark.asyncio
@pytest.mark.parametrize("commands", [[], ["pwd"] * 9, [""], [3], "pwd", ["x" * 8001]])
async def test_invalid_batches_do_nothing(h, commands) -> None:
    result = await h.call({"action": "run_many", "commands": commands})
    assert result["ok"] is False and not h.app.runs and not h.approver.requests


def test_schema_describes_and_bounds_both_actions() -> None:
    schema = json.loads((Path(__file__).parents[2] / "schemas/shell.json").read_text())
    jsonschema.validate({"action": "run_many", "commands": ["pwd", "ls"]}, schema)
    jsonschema.validate({"action": "output", "run_id": "shell-test", "max_lines": 2000}, schema)
    for call in (
        {"action": "run_many", "commands": ["pwd"] * 9},
        {"action": "output", "run_id": "shell-test", "grep": "a" * 2001},
    ):
        with pytest.raises(jsonschema.ValidationError):
            jsonschema.validate(call, schema)


@pytest.mark.asyncio
@pytest.mark.parametrize('bad', ['cat safe\u202efile', 'ls\x01', 'pwd\r'])
async def test_upstream_command_text_rule_preflights_the_entire_batch(h, bad) -> None:
    result = await h.call({'action': 'run_many', 'commands': ['pwd', bad]})
    assert result['ok'] is False
    assert h.app.runs == []
    assert h.approver.requests == []
