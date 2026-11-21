"""Parallel tool calls: parsing every call, the safe set, and the orchestrator batch path."""

from __future__ import annotations

import asyncio
import json
import threading
from typing import Any

import pytest

from agent_host.contracts.types.agent_environment import ClaimKind, ToolKind
from agent_host.contracts.types.errors import ValidationFailedError
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.core.parallel_tools import (
    UNANSWERED_ERROR,
    all_tool_calls,
    is_parallel_batch,
    parallel_invocation,
    unanswered_payloads,
)
from agent_host.core.tool_scheduler import ToolScheduler
from agent_host.tool_parser import ToolCallParser

WEB = {"name": "browse_web", "args": {"action": "fetch", "url": "https://example.com/a"}}


def test_parse_all_reads_every_call_in_order() -> None:
    parser = ToolCallParser()
    response = {"function_call": WEB, "function_calls": [
        WEB, {"name": "browse_web", "args": {"action": "search", "query": "x"}}]}
    calls = parser.parse_all(response)
    assert [c.arguments.get("action") for c in calls] == ["fetch", "search"]


def test_parse_all_falls_back_to_the_single_call() -> None:
    parser = ToolCallParser()
    assert [c.name for c in parser.parse_all({"function_call": WEB})] == ["browse_web"]
    assert parser.parse_all({"text": "hi"}) == []


def test_all_tool_calls_guards_against_mismatch() -> None:
    parser = ToolCallParser()
    first = parser.parse_response({"function_call": {"name": "files", "args": {}}})
    response = {"function_call": {"name": "files", "args": {}}, "function_calls": [WEB, WEB]}
    assert all_tool_calls(parser, response, first) == [first]
    assert all_tool_calls(object(), response, first) == [first]


def test_only_web_and_files_looks_run_in_parallel() -> None:
    parser = ToolCallParser()
    web = parser.parse_response({"function_call": WEB})
    shell = parser.parse_response({"function_call": {"name": "shell", "args": {}}})
    read = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "read", "path": "/w/a.txt"}}})
    find = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "find", "query": "invoice"}}})
    info = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "info", "path": "/w"}}})
    assert is_parallel_batch([web, web])
    assert is_parallel_batch([read, find, info, web])
    assert not is_parallel_batch([web])
    assert not is_parallel_batch([web, shell])
    run = parser.parse_response({"function_call": {
        "name": "shell", "args": {"action": "run", "command": "ls"}}})
    job = parser.parse_response({"function_call": {
        "name": "shell", "args": {"action": "run", "command": "npm start", "background": True}}})
    logs = parser.parse_response({"function_call": {
        "name": "shell", "args": {"action": "logs", "job_id": "j"}}})
    assert is_parallel_batch([run, run, read])
    assert parallel_invocation(run, 0).kind is ToolKind.SHELL
    assert not is_parallel_batch([run, job]) and not is_parallel_batch([run, logs])
    for action in ("create_folder", "rename", "copy", "propose", "apply", "undo"):
        change = parser.parse_response({"function_call": {
            "name": "files", "args": {"action": action}}})
        assert not is_parallel_batch([read, change]), action


def test_invocation_claims_the_host_and_dedupes_identical_calls() -> None:
    call = ToolCallParser().parse_response({"function_call": WEB})
    inv = parallel_invocation(call, 3)
    assert inv.call_id == "browse_web#3" and inv.kind is ToolKind.WEB
    assert [(c.kind, c.key) for c in inv.claims] == [(ClaimKind.HOST, "example.com")]
    assert inv.dedupe_key == parallel_invocation(call, 4).dedupe_key != ""


def test_unanswered_payloads() -> None:
    call = ToolCallParser().parse_response({"function_call": {"name": "shell", "args": {}}})
    assert unanswered_payloads([call]) == [
        ("shell", {"ok": False, "output": {"error": UNANSWERED_ERROR}})]


class _Bridge:
    def __init__(self) -> None:
        self.cards: list[str] = []

    async def send_request_message(self, *, payload: bytes, **_kw: Any) -> None:
        self.cards.append(payload.decode())

    def bind_request_sender(self, **kwargs: Any) -> Any:
        async def send(payload: bytes) -> None:
            await self.send_request_message(payload=payload, **kwargs)
        return send


class _Validator:
    def validate_tool_call(self, name: str, args: dict[str, Any]) -> None:
        if args.get("url") == "bad":
            raise ValidationFailedError("url is invalid")


def _orchestrator(execute: Any) -> tuple[PromptOrchestrator, _Bridge]:
    orch = object.__new__(PromptOrchestrator)
    bridge = _Bridge()

    async def run_blocking(*, func: Any, args: tuple[Any, ...], **_kw: Any) -> Any:
        return await asyncio.to_thread(func, *args)

    class _Executor:
        def execute(self, name: str, args: dict[str, Any]) -> dict[str, Any]:
            return execute(name, args)

    orch._ipc_bridge = bridge
    orch._validator = _Validator()
    orch._run_blocking = run_blocking
    orch._tool_executor = _Executor()
    orch._tool_timeout_seconds = 30.0
    orch._tool_scheduler = ToolScheduler()
    return orch, bridge


def test_batch_runs_concurrently_and_answers_every_call_in_order() -> None:
    all_running = threading.Barrier(4)

    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        # No call returns until all four are running, regardless of machine load.
        all_running.wait(timeout=10)
        return {"tool": name, "ok": True, "output": {"url": args["url"]}}

    orch, bridge = _orchestrator(execute)
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {
        "name": "browse_web", "args": {"action": "fetch", "url": f"https://h{i}.example/"}}})
        for i in range(4)]
    parts, content, checkpoint = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=True))
    assert all(p.function_response.response["ok"] for p in parts)
    assert [p.function_response.response["output"]["url"] for p in parts] == [
        f"https://h{i}.example/" for i in range(4)]
    assert sum('"executing"' in c for c in bridge.cards) == 4
    assert content == checkpoint
    assert content


def test_parallel_shell_outputs_stay_in_model_responses() -> None:
    from agent_host.contracts.types.result import Success

    output = '{"generated_output": "this belongs in the terminal"}'

    class Shell:
        async def execute(self, arguments, *, ctx):
            return Success({"ok": True, "run_id": "run-one", "exit_code": 0,
                            "summary": "Exit 0", "output": output})

    orch, bridge = _orchestrator(lambda *_: None)
    orch._async_plugins = {"shell": Shell()}
    orch._shell_tool_context = lambda **kwargs: None
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {
        "name": "shell", "args": {"action": "run", "command": command}}})
        for command in ("ls", "pwd")]
    parts, content, checkpoint = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=True))
    assert [p.function_response.response["output"] for p in parts] == [output, output]
    assert "generated_output" in checkpoint
    assert "generated_output" not in content and content.count("Exit 0") == 2
    cards = [json.loads(card)["tool"] for card in bridge.cards]
    assert [c["result"] for c in cards if c["status"] == "success"] == ["Exit 0", "Exit 0"]


def test_batch_model_turn_matches_the_responses() -> None:
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
        "action": "fetch", "url": f"https://h{i}.example/"}}}) for i in range(3)]
    rebuilt = PromptOrchestrator._model_content_for_tool_calls({"model_content": None}, calls)
    assert [p.function_call.name for p in rebuilt.parts] == ["browse_web"] * 3
    original = rebuilt.model_copy()
    assert PromptOrchestrator._model_content_for_tool_calls(
        {"model_content": original}, calls) is original


@pytest.mark.parametrize("authority", ["active", "cancelled", "unregistered", "cancel_during"])
def test_parallel_cards_use_real_parent_request_authority(authority: str) -> None:
    from agent_host.core.services.ipc_bridge import IPCBridge

    async def scenario() -> None:
        cards: list[dict[str, Any]] = []
        cancelled = {"r1"} if authority == "cancelled" else set()
        active = {} if authority == "unregistered" else {"r1": asyncio.current_task()}

        class Client:
            address = "parallel-test"
            async def send(self, payload: bytes) -> None:
                cards.append(json.loads(payload))

        orch, _ = _orchestrator(lambda name, args: {
            "tool": name, "ok": True, "output": {"url": args["url"]}})
        bridge = IPCBridge(server=None, active_tasks=active, cancelled_requests=cancelled)
        orch._ipc_bridge = bridge
        arrived = 0
        ready = asyncio.Event()

        async def execute_after_admission(*, func: Any, args: tuple[Any, ...], **_kw: Any) -> Any:
            nonlocal arrived
            arrived += 1
            if arrived == 2:
                if authority == "cancel_during":
                    cancelled.add("r1")
                ready.set()
            await ready.wait()
            return func(*args)

        orch._run_blocking = execute_after_admission
        parser = ToolCallParser()
        calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
            "action": "fetch", "url": f"https://h{i}.example/"}}}) for i in range(2)]
        try:
            parts, _, _ = await orch._run_parallel_batch(
                calls, client=Client(), request_id="r1", method="prompt", show_tool_call_card=True)
            assert len(parts) == 2
            statuses = [card["tool"]["status"] for card in cards]
            assert statuses.count("executing") == (2 if authority in {"active", "cancel_during"} else 0)
            assert statuses.count("success") == (2 if authority == "active" else 0)
        finally:
            await bridge.release_request_state("r1")
            bridge._storage_workers.close()

    asyncio.run(scenario())


def test_batch_isolates_validation_failures_and_crashes() -> None:
    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        if args["url"] == "https://boom.example/":
            raise RuntimeError("network exploded")
        return {"tool": name, "ok": True, "output": {"ok": 1}}

    orch, _bridge = _orchestrator(execute)
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {"name": "browse_web", "args": {
        "action": "fetch", "url": url}}}) for url in ("bad", "https://boom.example/",
                                                       "https://fine.example/")]
    parts, _, _ = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=False))
    responses = [p.function_response.response for p in parts]
    assert responses[0]["ok"] is False and "validation failed" in responses[0]["output"]["error"]
    assert responses[1]["ok"] is False and "network exploded" in responses[1]["output"]["error"]
    assert responses[2]["ok"] is True


def test_files_invocations_claim_their_path_for_reading() -> None:
    from agent_host.contracts.types.agent_environment import ClaimMode

    parser = ToolCallParser()
    read = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "read", "path": "/w/a.txt"}}})
    find = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "find", "query": "q", "folder_hint": "/w"}}})
    anywhere = parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "find", "query": "q"}}})
    for call, key in ((read, "/w/a.txt"), (find, "/w"), (anywhere, "/")):
        inv = parallel_invocation(call, 0)
        assert inv.kind is ToolKind.FILES
        assert [(c.kind, c.key, c.mode) for c in inv.claims] == [
            (ClaimKind.PATH, key, ClaimMode.READ)]


class _FilesPlugin:
    """Stands in for the files plugin: a sensitive path asks on a card, then runs."""

    def __init__(self) -> None:
        self.contexts: list[Any] = []

    async def execute_scoped(self, args: dict[str, Any], *, ctx: Any) -> dict[str, Any]:
        from agent_host.contracts.types.approval import ApprovalRequest

        self.contexts.append(ctx)
        if args["path"].startswith("/secret"):
            decision = await ctx.request_approval(ApprovalRequest(
                tool="files", title="Read a sensitive file", detail=args["path"],
                reasons=("sensitive",), risk="medium", offers_always=False,
                requires_owner_auth=False))
            if decision not in ("once", "always"):
                return {"tool": "files", "ok": False, "output": {"error": "denied"}}
        return await ctx.execute(args)


class _ApprovalPort:
    """Cards stay up until both have arrived: they must be shown at the same time."""

    def __init__(self, expected: int) -> None:
        self.cards: list[str] = []
        self.both_up = asyncio.Event()
        self.expected = expected

    def requester(self, *, client: Any, request_id: str) -> Any:
        async def ask(request: Any) -> str:
            self.cards.append(request.detail)
            if len(self.cards) == self.expected:
                self.both_up.set()
            await asyncio.wait_for(self.both_up.wait(), 2)
            return "once"
        return ask


def _files_orchestrator(execute: Any, port: Any) -> tuple[PromptOrchestrator, _Bridge, _FilesPlugin]:
    orch, bridge = _orchestrator(execute)
    plugin = _FilesPlugin()

    class _Executor:
        def execute(self, name: str, args: dict[str, Any]) -> dict[str, Any]:
            return execute(name, args)

        def get(self, name: str) -> Any:
            return plugin if name == "files" else None

    orch._tool_executor = _Executor()
    orch._approval_port = port
    return orch, bridge, plugin


def test_parallel_files_reads_card_each_sensitive_path() -> None:
    ran: list[str] = []

    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        ran.append(args["path"])
        return {"tool": name, "ok": True, "output": {"path": args["path"]}}

    port = _ApprovalPort(expected=2)
    orch, bridge, plugin = _files_orchestrator(execute, port)
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {
        "name": "files", "args": {"action": "read", "path": path}}})
        for path in ("/secret/a", "/w/plain.txt", "/secret/b")]
    parts, _, _ = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=True))
    assert sorted(port.cards) == ["/secret/a", "/secret/b"]  # both up together, one each
    assert sorted(ran) == ["/secret/a", "/secret/b", "/w/plain.txt"]
    assert [p.function_response.response["output"]["path"] for p in parts] == [
        "/secret/a", "/w/plain.txt", "/secret/b"]
    # The executing card follows the approval (inside execute), once per call.
    assert sum('"executing"' in c for c in bridge.cards) == 3
    assert len(plugin.contexts) == 3


def test_parallel_batch_mixed_web_and_files() -> None:
    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        return {"tool": name, "ok": True, "output": {"seen": args.get("path") or args.get("url")}}

    orch, _, plugin = _files_orchestrator(execute, _ApprovalPort(expected=0))
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": WEB}),
             parser.parse_response({"function_call": {
                 "name": "files", "args": {"action": "info", "path": "/w/report.pdf"}}})]
    assert is_parallel_batch(calls)
    parts, _, _ = asyncio.run(orch._run_parallel_batch(
        calls, client=None, request_id="r1", method="prompt", show_tool_call_card=False))
    assert [p.function_response.name for p in parts] == ["browse_web", "files"]
    assert [p.function_response.response["output"]["seen"] for p in parts] == [
        "https://example.com/a", "/w/report.pdf"]
    assert len(plugin.contexts) == 1  # only the files call went through the card path


def test_a_governor_change_reaches_the_app_for_the_vm() -> None:
    from agent_host.contracts.types.agent_environment import MemoryPressure, ResourceSample

    def execute(name: str, args: dict[str, Any]) -> dict[str, Any]:
        return {"tool": name, "ok": True, "output": {"url": args["url"]}}

    orch, bridge = _orchestrator(execute)
    orch._tool_scheduler = ToolScheduler(
        sampler=lambda: ResourceSample(memory_pressure=MemoryPressure.WARNING))
    parser = ToolCallParser()
    calls = [parser.parse_response({"function_call": {
        "name": "browse_web", "args": {"action": "fetch", "url": f"https://h{i}.example/"}}})
        for i in range(2)]
    asyncio.run(orch._run_parallel_batch(
        calls, client=object(), request_id="r1", method="prompt", show_tool_call_card=False))
    events = [card for card in bridge.cards if '"governor"' in card]
    assert len(events) == 1  # halved once (6 -> 3); the next halving waits an interval
    text = json.dumps(json.loads(events[0]))
    assert '"domain": "shell"' in text and '"action": "governor"' in text
    assert '"reason": "memory pressure"' in text and '"limit": 3.0' in text
