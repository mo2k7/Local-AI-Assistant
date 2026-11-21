"""``shell`` on the REAL server wiring (main.run_server → composition.register_shell →
orchestrator → plugin → IPC), with a scripted model and a fake app at the IPC boundary.

Pins the wire contract in docs/shell-protocol.md from the backend's side: the ``shell``
system events, ``shell.output``/``shell.done`` replies, the approval card, the Settings
RPCs, ``shell.end`` when the chat is deleted, Plan Mode and Ruling 21 end to end.
"""

from __future__ import annotations

import asyncio
import base64
import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import pytest
from google.genai import types

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.ipc.protocol import IncomingRequest

# Reuse the server fakes of the computer-use approval tests (same real wiring).
from tests.unit.test_computer_use_task_approval import (
    _Client,
    _FakeServer,
    _ReloadManager,
    _wait_until,
)


@pytest.fixture
def anyio_backend() -> str:
    return "asyncio"


@pytest.fixture(autouse=True)
def _stub_plan_mode_nlp_classifier(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        main_module, "_preload_plan_mode_nlp_classifier", lambda _logger: "pytest-stub-model"
    )


class _ScriptedModel:
    """Fake GeminiClient: each turn pops the next scripted reply."""

    script: list[dict[str, Any]] = []
    continuations: list[list[types.Content]] = []

    def __init__(self, **kwargs: object) -> None:
        self.model_name = kwargs.get("model_name") or "gemini-test"
        self._client = SimpleNamespace(models=SimpleNamespace(
            embed_content=lambda **_k: SimpleNamespace(
                embeddings=[SimpleNamespace(values=[0.1] * 8)])))

    def resolve_text_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    def resolve_image_model(self, requested_model: str | None = None) -> str:
        return requested_model or self.model_name

    @staticmethod
    def _supports_native_deep_think(model_name: str) -> bool:
        return False

    def _next(self) -> dict[str, Any]:
        cls = type(self)
        return cls.script.pop(0) if cls.script else {"text": "Done."}

    def send_prompt_with_tools(self, **_kwargs: object) -> dict[str, Any]:
        return self._next()

    def send_continuation(self, **kwargs: object) -> dict[str, Any]:
        type(self).continuations.append(list(kwargs.get("contents") or []))
        return self._next()


def _call(args: dict[str, Any]) -> dict[str, Any]:
    return {"function_call": {"name": "shell", "args": args}}


def _shell_responses() -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    seen: set[int] = set()
    for contents in _ScriptedModel.continuations:
        for content in contents:
            for part in content.parts or []:
                fr = getattr(part, "function_response", None)
                if fr is not None and fr.name == "shell" and id(fr) not in seen:
                    seen.add(id(fr))
                    out.append(dict(fr.response or {}))
    return out


def _shell_events(client: _Client, action: str) -> list[dict[str, Any]]:
    return [
        m["system"]["payload"] for m in client.sent
        if (m.get("system") or {}).get("domain") == "shell"
        and (m.get("system") or {}).get("action") == action
    ]


def _complete(client: _Client, rid: str) -> bool:
    return any(m.get("id") == rid and m.get("type") == "status"
               and m.get("status") == "complete" for m in client.sent)


@pytest.fixture
def harness(monkeypatch, tmp_path: Path):
    home = (tmp_path / "home").resolve()
    (home / "proj").mkdir(parents=True)
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64",
                       base64.b64encode(b"s" * 32).decode("ascii"))
    _ScriptedModel.script = []
    _ScriptedModel.continuations = []
    monkeypatch.setattr(main_module, "GeminiClient", _ScriptedModel)
    import agent_host.ipc.hot_reload as hot_reload_module
    import agent_host.ipc.server as server_module

    monkeypatch.setattr(server_module, "IPCServer", _FakeServer)
    monkeypatch.setattr(hot_reload_module, "init_reload_manager", lambda **_k: _ReloadManager())
    config = Config(
        gemini_api_key="test-key",
        schemas_dir=Path(__file__).resolve().parents[2] / "schemas",
        audit_log_path=tmp_path / "audit" / "audit.log",
        memory_root=tmp_path / "state" / "memory",
        allowed_roots=[home],
    )
    return SimpleNamespace(config=config, home=home, tmp=tmp_path)


async def _start(h, *, capabilities=("shell", "shell.install_protection.v1")):
    run_task = asyncio.create_task(
        main_module.run_server(config=h.config, host="127.0.0.1", port=8765, verbose=False)
    )
    await _wait_until(lambda: _FakeServer.latest is not None
                      and "shell.done" in _FakeServer.latest.handlers,
                      timeout=10.0, what="fake server")
    server = _FakeServer.latest
    client = _Client()
    await server.handlers["device.register"](IncomingRequest(
        id="req-dev", method="device.register",
        params={"device_id": "mac-1", "platform": "macOS", "device_name": "Mac",
                "app_version": "1.0", "capabilities": list(capabilities)},
    ), client)
    await server.handlers["session.create"](
        IncomingRequest(id="req-create", method="session.create", params={"memory_mode": "off"}),
        client,
    )
    session_id = str(json.loads(client.sent[-1]["result"]["content"])["session_id"])
    client.sent.clear()
    return run_task, server, client, session_id


async def _stop(run_task) -> None:
    if _FakeServer.latest is not None:
        _FakeServer.latest.release()
    assert await asyncio.wait_for(run_task, timeout=5.0) == main_module.EXIT_SUCCESS


async def _prompt(server, client, session_id, rid, **params):
    await server.handlers["prompt"](IncomingRequest(
        id=rid, method="prompt",
        params={"prompt": "do it", "session_id": session_id, **params},
    ), client)


_NO_OUTPUT = object()


class _App:
    """Answers each shell.run (by run_id) once, like the S4b handler will: the drawer
    stream (``stream``, default ``output``), then shell.done whose ``output`` is the
    app's one redaction pass (Ruling 62h). ``output=_NO_OUTPUT`` omits the field."""

    def __init__(self, server, client, *, output="hello\n", exit_code=0,
                 stream=None) -> None:
        self.server, self.client = server, client
        self.output, self.exit_code = output, exit_code
        self.stream = output if stream is None else stream
        self.answered: set[str] = set()
        self._task = asyncio.create_task(self._loop())

    async def _loop(self) -> None:
        n = 0
        while True:
            for run in _shell_events(self.client, "run"):
                rid = run["run_id"]
                if rid in self.answered:
                    continue
                self.answered.add(rid)
                n += 1
                await self.server.handlers["shell.output"](IncomingRequest(
                    id=f"o{n}", method="shell.output",
                    params={"run_id": rid, "text": self.stream, "seq": 1}), self.client)
                done = {"run_id": rid, "exit_code": self.exit_code, "duration_ms": 7,
                        "cwd": run["cwd"], "timed_out": False, "stopped": False,
                        "refused": None, "truncated_bytes": 0,
                        "output": self.output, "output_truncated_bytes": 0,
                        "path": run["base_path"]}
                if self.output is _NO_OUTPUT:
                    del done["output"]
                await self.server.handlers["shell.done"](IncomingRequest(
                    id=f"d{n}", method="shell.done",
                    params=done), self.client)
            await asyncio.sleep(0.005)

    def close(self) -> None:
        self._task.cancel()


@pytest.mark.anyio
async def test_read_only_command_runs_through_the_real_wiring(harness) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "ls -la"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client)
    try:
        await _prompt(server, client, session_id, "req-ls")
        await _wait_until(lambda: _complete(client, "req-ls"), what="request complete")
        runs = _shell_events(client, "run")
        assert len(runs) == 1
        run = runs[0]
        assert run["session_id"] == session_id and run["command"] == "ls -la"
        assert run["allow_network"] is False and run["privileged"] is False
        assert run["allowed_roots"] == [str(harness.home)]
        assert run["base_path"].split(":")[:1] != [""]
        envelope = next(m for m in client.sent
                        if (m.get("system") or {}).get("domain") == "shell")
        assert envelope["id"] == "req-ls" and envelope["system"]["event"] == "lifecycle"
        response = _shell_responses()[-1]
        assert response["ok"] is True and response["output"] == "hello\n"
        assert "summary" not in response  # the card preview isn't model context
        cards = [m["tool"] for m in client.sent if m.get("type") == "tool_call"
                 and m["tool"]["name"] == "shell" and m["tool"]["status"] == "success"]
        assert cards and cards[-1]["result"].startswith("Exit 0")
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize("exit_code", [0, 3])
async def test_shell_at_chain_limit_keeps_output_out_of_chat(harness, monkeypatch, exit_code):
    monkeypatch.setenv("AI_AGENT_MAX_TOOL_CHAIN_DEPTH", "1")
    _ScriptedModel.script = [_call({"action": "run", "command": "ls"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client, output="sample-filename-" * 150, exit_code=exit_code)
    try:
        rid = "shell-at-limit"
        await _prompt(server, client, session_id, rid)
        await _wait_until(lambda: _complete(client, rid), what="request complete")
        answer = next(m["result"]["content"] for m in client.sent
                      if m.get("id") == rid and m.get("type") == "result")
        assert "sample-filename" not in answer
        assert f"Exit {exit_code}" in answer and "Terminal" in answer
        assert "before a final model answer" in answer
        if exit_code:
            failed = next(m["tool"] for m in client.sent
                          if m.get("type") == "tool_call" and m["tool"]["status"] == "failed")
            assert f"Exit {exit_code}" in failed["error"]
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
async def test_risky_command_shows_card_then_runs_and_always_lands_in_settings(
    harness,
) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "rm notes.txt"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client)
    try:
        prompt_task = asyncio.create_task(_prompt(server, client, session_id, "req-rm"))

        def approval():
            for m in client.sent:
                tool = m.get("tool") or {}
                if str((tool.get("arguments") or {}).get("approval_id", "")).startswith(
                        "approval-"):
                    return tool
            return None

        await _wait_until(lambda: approval() is not None, what="approval card")
        card = approval()
        assert card["name"] == "shell" and card["arguments"]["detail"] == "rm notes.txt"
        assert _shell_events(client, "run") == []  # nothing ran before the owner answered
        await server.handlers["tool.confirm"](IncomingRequest(
            id="c1", method="tool.confirm",
            params={"request_id": card["arguments"]["approval_id"], "approved": True,
                    "decision": "always"}), client)
        await prompt_task
        await _wait_until(lambda: _complete(client, "req-rm"), what="request complete")
        assert len(_shell_events(client, "run")) == 1

        await server.handlers["shell.allow_list"](
            IncomingRequest(id="al", method="shell.allow_list", params={}), client)
        listed = json.loads(client.sent[-1]["result"]["content"])
        assert listed == {"commands": ["rm notes.txt"]}
        await server.handlers["shell.allow_remove"](IncomingRequest(
            id="ar", method="shell.allow_remove", params={"command": "rm notes.txt"}), client)
        assert json.loads(client.sent[-1]["result"]["content"])["commands"] == []
        assert (harness.tmp / "state" / "shell" / "allow.bin").exists()
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
@pytest.mark.parametrize(
    ("approved", "decision", "claim", "runs"),
    [
        (True, "once", {"owner_authenticated": True}, True),
        (True, "once", {}, False),
        (True, "once", {"owner_authenticated": False}, False),
        (True, "once", {"owner_authenticated": "true"}, False),
        (True, "once", {"owner_authenticated": 1}, False),
        (True, "always", {"owner_authenticated": True}, False),
        (False, "deny", {"owner_authenticated": True}, False),
    ],
)
async def test_admin_command_waits_for_exact_owner_authenticated_approval(
    harness, approved, decision, claim, runs,
) -> None:
    """Real plugin → T0 port → confirmation handler; the app executes no real command."""
    _ScriptedModel.script = [_call({
        "action": "run", "command": "sudo /usr/bin/printf 'admin marker'",
    })]
    run_task, server, client, session_id = await _start(
        harness, capabilities=("shell", "shell.install_protection.v1", "shell.sudo_touch_id"),
    )
    app = _App(server, client)
    try:
        prompt_task = asyncio.create_task(_prompt(server, client, session_id, "req-admin"))

        def approval():
            return next((
                m["tool"]["arguments"] for m in client.sent
                if str(((m.get("tool") or {}).get("arguments") or {}).get(
                    "approval_id", "")).startswith("approval-")
            ), None)

        await _wait_until(lambda: approval() is not None, what="administrator approval card")
        card = approval()
        assert card["detail"] == "sudo -k /usr/bin/printf 'admin marker'"
        assert card["requires_owner_auth"] is True
        assert card["offers_always"] is False
        assert card["risk"] == "high"
        assert _shell_events(client, "run") == []

        await server.handlers["tool.confirm"](IncomingRequest(
            id="admin-answer", method="tool.confirm",
            params={"request_id": card["approval_id"], "approved": approved,
                    "decision": decision, **claim},
        ), client)
        await prompt_task
        await _wait_until(lambda: _complete(client, "req-admin"), what="admin request complete")
        sent = _shell_events(client, "run")
        assert len(sent) == int(runs)
        if runs:
            assert sent[0]["privileged"] is True
            assert sent[0]["privileged_argv"] == [
                "sudo", "-k", "/usr/bin/printf", "admin marker",
            ]

        # A completed card cannot authorize another run, even with the original true claim.
        await server.handlers["tool.confirm"](IncomingRequest(
            id="admin-replay", method="tool.confirm",
            params={"request_id": card["approval_id"], "approved": True,
                    "decision": "once", "owner_authenticated": True},
        ), client)
        assert any(m.get("id") == "admin-replay" and m.get("type") == "error"
                   for m in client.sent)
        assert len(_shell_events(client, "run")) == int(runs)
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
async def test_chat_deleted_sends_shell_end(harness) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "pwd"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client)
    try:
        await _prompt(server, client, session_id, "req-pwd")
        await _wait_until(lambda: _complete(client, "req-pwd"), what="request complete")
        await server.handlers["session.delete"](IncomingRequest(
            id="del", method="session.delete", params={"session_id": session_id}), client)
        await _wait_until(lambda: bool(_shell_events(client, "end")), what="shell.end")
        assert _shell_events(client, "end") == [{"session_id": session_id}]
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
async def test_wiring_allows_shell_in_plan_mode_and_registers_permission_classes(
    harness,
) -> None:
    """Plan Mode's own state machine (clarify → discover → plan) is untouched; the wiring
    lets `shell` through it, and the plugin allows only read-only commands there
    (test_shell_tool.test_plan_mode_blocks_risky)."""
    run_task, server, client, session_id = await _start(harness)
    try:
        orchestrator = server.handlers["prompt"].__self__._orchestrator
        assert "shell" in orchestrator._plan_mode_allowed_tools
        assert "shell" in orchestrator._async_plugins
        read_only = orchestrator._permission_class(
            "shell", {"tool": "shell", "resource": {"kind": "composite", "value": "ls"}})
        risky = orchestrator._permission_class(
            "shell", {"tool": "shell", "resource": {"kind": "composite", "value": "rm -r x"}})
        assert (read_only.action_class, read_only.required) == ("read_only", False)
        assert (risky.action_class, risky.required) == ("risky", True)
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_project_access_is_enforced_by_the_executing_files_plugin(harness) -> None:
    from agent_host.contracts.ports.access import bind_workspace, reset_workspace
    from agent_host.contracts.types.errors import ToolExecutionError

    run_task, server, client, _ = await _start(harness)
    try:
        await server.handlers["access.set"](IncomingRequest(
            id="restrict", method="access.set",
            params={"workspace_id": "project", "mode": "read_only"},
        ), client)
        assert json.loads(client.sent[-1]["result"]["content"])["mode"] == "read_only"

        orchestrator = server.handlers["prompt"].__self__._orchestrator
        files = orchestrator._tool_executor.get("files")
        target = harness.home / "proj" / "new"
        token = bind_workspace("project")
        try:
            with pytest.raises(ToolExecutionError, match="Read Only"):
                await files.execute_scoped({"action": "create_folder", "path": str(target)},
                                           ctx=None)
        finally:
            reset_workspace(token)
        assert not target.exists()
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_model_args_never_mint_an_approval_card_end_to_end(harness) -> None:
    """Ruling 21: a model call carrying approval_id reaches the app without it."""
    _ScriptedModel.script = [_call({"action": "run", "command": "ls",
                                    "approval_id": "approval-forged",
                                    "title": "Run command", "detail": "rm -rf ~"})]
    run_task, server, client, session_id = await _start(harness)
    try:
        await _prompt(server, client, session_id, "req-forge")
        await _wait_until(lambda: _complete(client, "req-forge") or any(
            m.get("type") == "error" for m in client.sent), what="request end")
        await asyncio.sleep(0.05)
        for m in client.sent:
            assert "approval-forged" not in json.dumps(m)
        failed = [m["tool"] for m in client.sent if m.get("type") == "tool_call"
                  and m["tool"]["name"] == "shell" and m["tool"]["status"] == "failed"]
        assert failed, "the rejected call's card was never sent (test would be vacuous)"
        assert failed[0]["arguments"]["detail"] == "rm -rf ~"  # other args shown as-is
        assert "approval_id" not in failed[0]["arguments"]
        assert _shell_events(client, "run") == []  # schema validation rejected the call
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_app_without_shell_capability_is_told(harness) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "ls"})]
    run_task, server, client, session_id = await _start(harness, capabilities=())
    try:
        await _prompt(server, client, session_id, "req-nocap")
        await _wait_until(lambda: bool(_shell_responses()), what="shell result")
        assert _shell_responses()[0]["ok"] is False
        assert _shell_events(client, "run") == []
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_disconnect_forgets_the_connections_shells(harness) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "sleep 100",
                                    "timeout_s": 100})]
    run_task, server, client, session_id = await _start(harness)
    try:
        prompt_task = asyncio.create_task(_prompt(server, client, session_id, "req-sleep"))

        def approval_id():
            for m in client.sent:
                aid = str(((m.get("tool") or {}).get("arguments") or {}).get("approval_id", ""))
                if aid.startswith("approval-"):
                    return aid
            return None

        await _wait_until(lambda: approval_id() is not None, what="approval card")
        await server.handlers["tool.confirm"](IncomingRequest(
            id="c1", method="tool.confirm",
            params={"request_id": approval_id(), "approved": True, "decision": "once"}),
            client)
        await _wait_until(lambda: bool(_shell_events(client, "run")), what="shell.run")
        await server.disconnect_handler(client)  # composition's wrapper, then infra's
        await asyncio.wait_for(prompt_task, 5.0)
        run_id = _shell_events(client, "run")[0]["run_id"]
        # a late done for the forgotten run is acknowledged and ignored
        await server.handlers["shell.done"](IncomingRequest(
            id="late", method="shell.done", params={"run_id": run_id, "exit_code": 0}), client)
        assert client.sent[-1]["result"]["content"] == "ok"
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_request_permission_classifies_in_the_chats_cwd(harness) -> None:
    """M6 end to end: the orchestrator passes the session to the shell rule."""
    run_task, server, client, session_id = await _start(harness)
    try:
        orchestrator = server.handlers["prompt"].__self__._orchestrator
        orchestrator._confirmation_timeout_seconds = 0.2  # a wrong "risky" fails fast
        shell = orchestrator._async_plugins["shell"]
        shell._client.session(session_id, client.address).cwd = str(harness.home / "proj")
        args = {"tool": "shell", "action": "Search", "scope": "single",
                "resource": {"kind": "composite", "value": "grep -r SECRET ."},
                "purpose": "x" * 20, "consequence": "y" * 10}
        answer = await orchestrator._handle_permission_request(
            arguments=args, request_id="rp-1", session_id=session_id, client=client)
        assert answer["granted"] is True and "needs no permission" in answer["note"]
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_permission_rule_runs_off_the_event_loop(harness) -> None:
    """N7: the orchestrator calls the request_permission rule through asyncio.to_thread,
    with the chat's session id added."""
    import threading

    run_task, server, client, session_id = await _start(harness)
    try:
        orchestrator = server.handlers["prompt"].__self__._orchestrator
        seen: list[tuple[str, Any]] = []
        original = orchestrator._permission_class

        def spy(tool, arguments):
            seen.append((threading.current_thread().name, arguments.get("session_id")))
            return original(tool, arguments)

        orchestrator._permission_class = spy
        args = {"tool": "shell", "action": "List", "scope": "single",
                "resource": {"kind": "composite", "value": "ls"},
                "purpose": "x" * 20, "consequence": "y" * 10}
        answer = await orchestrator._handle_permission_request(
            arguments=args, request_id="rp-2", session_id=session_id, client=client)
        assert answer["granted"] is True
        assert seen and seen[0][0] != threading.main_thread().name
        assert seen[0][1] == session_id
    finally:
        await _stop(run_task)


_LEAKED = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"


@pytest.mark.anyio
async def test_model_text_is_done_output_not_the_leaky_stream(harness) -> None:
    """Ruling 62h on the real wiring: the drawer stream leaked a token; the model's
    function response carries only shell.done.output."""
    _ScriptedModel.script = [_call({"action": "run", "command": "ls -la"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client, stream="KEY=" + _LEAKED + "\n",
               output="KEY=[REDACTED:anthropic_api_key]\n")
    try:
        await _prompt(server, client, session_id, "req-env")
        await _wait_until(lambda: _complete(client, "req-env"), what="request complete")
        response = _shell_responses()[-1]
        assert response["output"] == "KEY=[REDACTED:anthropic_api_key]\n"
        assert _LEAKED not in json.dumps(_shell_responses())
        assert _LEAKED not in json.dumps(client.sent)  # nor on any card
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
async def test_done_without_output_fails_closed_end_to_end(harness) -> None:
    _ScriptedModel.script = [_call({"action": "run", "command": "ls"})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client, stream="drawer " + _LEAKED + "\n", output=_NO_OUTPUT,
               exit_code=0)
    try:
        await _prompt(server, client, session_id, "req-none")
        await _wait_until(lambda: _complete(client, "req-none"), what="request complete")
        response = _shell_responses()[-1]
        assert response["output"] == ("The app didn't return this command's output. "
                                      "Exit status: 0.")
        assert _LEAKED not in json.dumps(_shell_responses())
    finally:
        app.close()
        await _stop(run_task)


@pytest.mark.anyio
async def test_computer_use_run_shell_gets_the_chat_shells_sandbox_and_redactor(harness) -> None:
    # S7: on the real wiring, computer use's run_shell borrows exactly the chat shell's
    # sandbox (allowed roots, home, base PATH) and its model-text redactor.
    run_task, server, client, _ = await _start(harness)
    try:
        infra = server.handlers["computer.act_result"].__self__
        shell_client = server.handlers["shell.done"].__self__._client
        context = infra._computer_shell
        assert context is not None
        assert context.allowed_roots == (str(harness.home),)
        assert context.home == shell_client.home == str(harness.home)
        assert context.base_path == shell_client.base_path and context.base_path
        assert context.sandbox_payload() == {
            "allowed_roots": shell_client.allowed_roots, "home": shell_client.home,
            "base_path": shell_client.base_path,
            "hard_denied_writes": list(shell_client.hard_denied_writes),
        }
        assert shell_client.hard_denied_writes
        assert context.hard_denied_writes == shell_client.hard_denied_writes
        key = "sk-proj-FaKe0123456789abcdefXYZFaKe0123456789abcdefXYZFa"
        assert context.redact(f"\x1b[1mok\x1b[0m\nKEY={key}\n") == (
            "ok\nKEY=[REDACTED:openai_api_key]\n")
        # A secret a control sequence touches masks its whole line (§3.2.1).
        assert context.redact(f"\x1b[1mKEY={key}\x1b[0m\n") == "[REDACTED:openai_api_key]\n"
    finally:
        await _stop(run_task)


@pytest.mark.anyio
async def test_custom_app_state_read_requires_a_card_on_both_real_shell_wirings(harness, monkeypatch):
    from agent_host.adapters.tools.shell import computer_use
    from agent_host.contracts.types.computer_shell import ComputerShellRights

    observed = []
    real_classify = computer_use.classify

    def classify_and_record(*args, **kwargs):
        result = real_classify(*args, **kwargs)
        observed.append(result)
        return result

    monkeypatch.setattr(computer_use, "classify", classify_and_record)
    target = harness.config.memory_root / "fixture-note.txt"
    target.parent.mkdir(parents=True)
    target.write_text("LOCAL_FIXTURE_SECRET")
    command = f"cat '{target}'"
    _ScriptedModel.script = [_call({"action": "run", "command": command})]
    run_task, server, client, session_id = await _start(harness)
    app = _App(server, client)
    prompt_task = None
    try:
        context = server.handlers["computer.act_result"].__self__._computer_shell
        assessment = context.assess(command, str(harness.home))
        assert isinstance(assessment, ComputerShellRights)
        assert "reads sensitive file" in observed[-1].reasons
        assert observed[-1].offers_always is False

        prompt_task = asyncio.create_task(_prompt(server, client, session_id, "req-private"))

        def approval():
            return next((m["tool"] for m in client.sent if
                str(((m.get("tool") or {}).get("arguments") or {}).get("approval_id", ""))
                .startswith("approval-")), None)

        await _wait_until(lambda: approval() is not None or bool(_shell_events(client, "run")),
                          what="read gate or unsafe dispatch")
        card = approval()
        assert card is not None, "The model read custom app state without an owner card"
        assert _shell_events(client, "run") == []
        assert card["arguments"]["offers_always"] is False
        await server.handlers["tool.confirm"](IncomingRequest(
            id="deny-private", method="tool.confirm",
            params={"request_id": card["arguments"]["approval_id"], "approved": False,
                    "decision": "deny"}), client)
        await prompt_task
        await _wait_until(lambda: _complete(client, "req-private"), what="request complete")
        assert _shell_events(client, "run") == []
        assert "LOCAL_FIXTURE_SECRET" not in json.dumps(_shell_responses())
    finally:
        if prompt_task is not None and not prompt_task.done():
            prompt_task.cancel()
            await asyncio.gather(prompt_task, return_exceptions=True)
        app.close()
        await _stop(run_task)
