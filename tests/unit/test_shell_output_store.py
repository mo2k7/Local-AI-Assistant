"""Bounded, per-chat retrieval of already-redacted output; never a command replay."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.output_store import OutputStore
from tests.unit.test_shell_tool import h as _shell_harness_fixture

h = _shell_harness_fixture


def test_lines_and_literal_grep_are_paged_without_regex_execution() -> None:
    store = OutputStore()
    store.put("one", "alpha\nbeta .*\ngamma\nbeta [x]\nlast")
    assert store.get("one", offset_line=1, max_lines=2, grep=None) == ("beta .*\ngamma\n", 5)
    assert store.get("one", offset_line=0, max_lines=20, grep=".*") == ("beta .*\n", 1)
    assert store.get("one", offset_line=1, max_lines=1, grep="beta") == ("beta [x]\n", 2)
    assert store.get("one", offset_line=50, max_lines=1, grep=None) == ("", 5)
    assert store.get("one", offset_line=0, max_lines=1, grep="(a+)+$") == ("", 0)


@pytest.mark.parametrize(("text", "count"), [("", 0), ("\n", 1), ("a\n\n", 2), ("a", 1)])
def test_empty_and_final_lines(text: str, count: int) -> None:
    store = OutputStore()
    store.put("one", text)
    assert store.get("one", offset_line=0, max_lines=20, grep=None) == (text, count)


def test_twenty_first_run_evicts_oldest_and_reads_do_not_extend_retention() -> None:
    store = OutputStore()
    for i in range(20):
        store.put(str(i), str(i))
    assert store.get("0", offset_line=0, max_lines=1, grep=None) == ("0", 1)
    store.put("20", "new")
    with pytest.raises(KeyError):
        store.get("0", offset_line=0, max_lines=1, grep=None)
    assert store.get("1", offset_line=0, max_lines=1, grep=None) == ("1", 1)


def test_store_bounds_utf8_bytes_without_partial_codepoints() -> None:
    store = OutputStore(max_runs=2, max_bytes_per_run=10)
    store.put("unicode", "🦀" * 10)
    text, count = store.get("unicode", offset_line=0, max_lines=1, grep=None)
    assert text == "🦀🦀" and count == 1
    assert len(text.encode()) <= 10


@pytest.mark.parametrize(
    "kwargs",
    [
        {"offset_line": -1},
        {"offset_line": True},
        {"max_lines": 0},
        {"max_lines": 2001},
        {"max_lines": True},
        {"grep": "x" * 2001},
        {"grep": 3},
    ],
)
def test_invalid_queries_are_rejected(kwargs: dict) -> None:
    store = OutputStore()
    store.put("one", "hello\n")
    query = dict(offset_line=0, max_lines=10, grep=None) | kwargs
    with pytest.raises(ValueError):
        store.get("one", **query)


@pytest.mark.asyncio
async def test_retrieve_output_beyond_model_cap_without_rerunning(h) -> None:
    lines = [f"ordinary {i:05d} " + "x" * 50 + "\n" for i in range(5000)]
    h.app.output = "".join(lines)
    run = await h.run("cat large.log")
    assert len(run["output"]) <= 30_000 and lines[2500] not in run["output"]
    events, cards = len(h.app.runs), len(h.approver.requests)
    page = await h.call(
        {"action": "output", "run_id": run["run_id"], "offset_line": 2500, "max_lines": 2}
    )
    assert page["ok"] is True and page["output"] == "".join(lines[2500:2502])
    assert page["total_lines"] == 5000 and page["next_offset_line"] == 2502
    assert page["run_id"] == run["run_id"]
    assert len(h.app.runs) == events and len(h.approver.requests) == cards


@pytest.mark.asyncio
async def test_retrieved_output_is_redacted_filtered_and_chat_scoped(h) -> None:
    secret = "ghp_" + "aB0123456789" * 4
    h.app.output = (
        "diff --git a/ordinary.txt b/ordinary.txt\n"
        + "+ordinary\n" * 5000
        + f"+{secret}\n"
        + "diff --git a/.env b/.env\n+PRIVATE_UNPATTERNED_VALUE\n"
    )
    h.app.stream = "drawer-only-sensitive-text\n"
    run = await h.run("git diff")
    page = await h.call({"action": "output", "run_id": run["run_id"], "grep": "REDACTED"})
    assert page["ok"] is True and "REDACTED" in page["output"]
    all_text = await h.call({"action": "output", "run_id": run["run_id"], "offset_line": 4800})
    for value in (secret, "PRIVATE_UNPATTERNED_VALUE", "drawer-only-sensitive-text"):
        assert value not in json.dumps(all_text)
    other = await h.call({"action": "output", "run_id": run["run_id"]}, session_id="another-chat")
    assert other["ok"] is False and "this chat" in other["output"]
    await h.client.end_session("chat-1")
    gone = await h.call({"action": "output", "run_id": run["run_id"]})
    assert gone["ok"] is False


@pytest.mark.asyncio
async def test_withheld_git_and_missing_done_output_never_enter_store(h) -> None:
    for done in ({"output_has_gaps": True}, {"output": None}):
        h.app.output = "+PRIVATE_UNPATTERNED_VALUE\n"
        h.app.done = done
        run = await h.run("git diff")
        page = await h.call({"action": "output", "run_id": run["run_id"]})
        assert "PRIVATE_UNPATTERNED_VALUE" not in json.dumps(page)
        assert page["ok"] is False


@pytest.mark.asyncio
async def test_unknown_and_evicted_run_ids_are_clear(h) -> None:
    first = await h.run("pwd")
    for _ in range(20):
        await h.run("pwd")
    for run_id in (first["run_id"], "shell-missing"):
        result = await h.call({"action": "output", "run_id": run_id})
        assert result["ok"] is False
        assert "not available" in result["output"] and "this chat" in result["output"]


@pytest.mark.asyncio
@pytest.mark.parametrize("args", [{"offset_line": -1}, {"max_lines": 2001}, {"grep": "x" * 2001}])
async def test_output_action_validates_before_read(h, args) -> None:
    result = await h.call({"action": "output", "run_id": "shell-missing", **args})
    assert result["ok"] is False and not h.app.runs and not h.approver.requests


@pytest.mark.asyncio
async def test_refused_runs_also_have_unique_run_ids(h) -> None:
    first = await h.run("sudo ls /var/root")
    second = await h.run("sudo ls /var/root")
    assert first["ok"] is False and second["ok"] is False
    assert first["run_id"].startswith("shell-") and first["run_id"] != second["run_id"]


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["sudo ls /var/root", "rm notes.txt"])
async def test_nonexecuted_result_id_matches_its_audit_decision(h, command) -> None:
    h.approver.decisions = ["deny"]
    result = await h.run(command)
    assert result["ok"] is False and not h.app.runs
    assert h.audit[-1][1]["run_id"] == result["run_id"]


@pytest.mark.asyncio
async def test_output_result_matches_protocol_fixture(h) -> None:
    h.client.existing_session("chat-1").outputs.put("shell-example", "one\ntwo\nthree\nfour\n")
    result = await h.call(
        {"action": "output", "run_id": "shell-example", "offset_line": 1, "max_lines": 2}
    )
    result.pop("summary")  # The orchestrator keeps the card preview outside the model result.
    fixture = Path(__file__).parents[1] / "fixtures/shell/protocol/shell_output_result.json"
    assert result == json.loads(fixture.read_text())
