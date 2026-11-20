"""A full backend (real composition root, orchestrator and handlers) with a scripted model.

Runs tests drive the backend through ``server.handlers`` exactly as the app does, and assert on
what the fake model received. The model runs in the backend's worker threads, so a script may
block on a ``threading.Event`` to hold a call open while the test steers.
"""

from __future__ import annotations

import asyncio
import base64
import faulthandler
import itertools
import json
import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from google.genai import types

from agent_host import main as main_module
from agent_host.config import Config
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyClient, _DummyReloadManager, _FakeServer, _continuation_ready_client,
    _create_test_session, _wait_for_fake_server,
)


@dataclass
class ModelCall:
    kind: str                                  # "first" (send_prompt_with_tools) | "continuation"
    prompt: str | None
    contents: list[types.Content] | None
    system_instruction: str
    index: int = 0
    tool_names: tuple[str, ...] = ()

    @property
    def task_text(self) -> str:
        if self.prompt is not None:
            return self.prompt
        first = (self.contents or [types.Content(role="user", parts=[])])[0]
        return "".join(part.text or "" for part in first.parts or [])

    def user_texts(self) -> list[str]:
        """Every text part of every user turn, in order."""
        return [part.text for content in self.contents or [] if content.role == "user"
                for part in content.parts or [] if part.text]

    def function_responses(self) -> list[dict[str, Any]]:
        return [dict(part.function_response.response or {})
                for content in self.contents or [] for part in content.parts or []
                if part.function_response]


Script = Callable[[ModelCall], dict[str, Any]]

# A harness test never hangs the suite: past HANG_CANCEL_S the test is cancelled (it fails);
# a synchronous spin the loop can't interrupt dumps every thread's stack and exits.
HANG_CANCEL_S = 90.0
HANG_DUMP_S = 180.0


def text(answer: str) -> dict[str, Any]:
    return {"text": answer}


def call(name: str, **args: Any) -> dict[str, Any]:
    return {"function_call": {"name": name, "args": args}}


class RecordingClient(_DummyClient):
    def __init__(self) -> None:
        super().__init__()
        self.changed = asyncio.Event()

    async def send(self, data: bytes) -> None:
        await super().send(data)
        self.changed.set()


@dataclass
class RunHarness:
    monkeypatch: Any
    tmp_path: Path
    script: Script
    plugins: dict[str, Any] = field(default_factory=dict)
    model_calls: list[ModelCall] = field(default_factory=list)

    async def __aenter__(self) -> RunHarness:
        test = asyncio.current_task()
        self._watchdog = asyncio.get_running_loop().call_later(
            HANG_CANCEL_S, lambda: test.cancel(f"RunHarness: over {HANG_CANCEL_S:.0f} s") if test else None)
        faulthandler.dump_traceback_later(HANG_DUMP_S, exit=True)
        mp = self.monkeypatch
        mp.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"m" * 32).decode())
        mp.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "test")
        harness = self
        original_init = PromptOrchestrator.__init__

        def init(orchestrator: PromptOrchestrator, **kwargs: Any) -> None:
            original_init(orchestrator, **kwargs)
            orchestrator._async_plugins = {**orchestrator._async_plugins, **harness.plugins}
            harness.orchestrator = orchestrator

        mp.setattr(PromptOrchestrator, "__init__", init)
        lock = threading.Lock()
        counter = itertools.count(1)

        def record(kind: str, kwargs: dict[str, Any]) -> dict[str, Any]:
            contents = kwargs.get("contents")
            model_call = ModelCall(
                kind=kind, prompt=kwargs.get("prompt"),
                contents=list(contents) if contents is not None else None,
                system_instruction=str(kwargs.get("system_instruction") or ""),
                index=next(counter), tool_names=tuple(t["name"] for t in kwargs["tools"]))
            with lock:
                harness.model_calls.append(model_call)
            return harness.script(model_call)

        class Model:
            def __init__(self, **_kwargs: Any) -> None:
                pass

            def send_prompt_with_tools(self, **kwargs: Any) -> dict[str, Any]:
                return record("first", kwargs)

            def send_continuation(self, **kwargs: Any) -> dict[str, Any]:
                return record("continuation", kwargs)

        mp.setattr(main_module, "GeminiClient", _continuation_ready_client(Model))
        import agent_host.ipc.hot_reload as reload_module
        import agent_host.ipc.server as server_module
        mp.setattr(server_module, "IPCServer", _FakeServer)
        mp.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
        config = Config(gemini_api_key="test", schemas_dir=Path("schemas").resolve(),
                        audit_log_path=self.tmp_path / "audit.log",
                        memory_root=self.tmp_path / "memory", allowed_roots=[self.tmp_path])
        self._run = asyncio.create_task(main_module.run_server(
            config=config, host="127.0.0.1", port=8765, verbose=False))
        self.server = await _wait_for_fake_server()
        self.client = RecordingClient()
        return self

    async def __aexit__(self, *_exc: object) -> None:
        try:
            if _FakeServer.latest:
                _FakeServer.latest.release()
            assert await asyncio.wait_for(self._run, timeout=10) == main_module.EXIT_SUCCESS
        finally:
            self._watchdog.cancel()
            faulthandler.cancel_dump_traceback_later()

    @property
    def run_manager(self) -> Any:
        """The composition root's RunManager (behind the orchestrator's run-hooks lookup)."""
        return self.orchestrator._run_hooks.__self__

    # -- driving ---------------------------------------------------------------------

    async def session(self) -> str:
        return await _create_test_session(self.server, self.client)

    async def prompt(self, request_id: str, prompt: str, **params: Any) -> str:
        session_id = await self.session()
        await self.server.handlers["prompt"](IncomingRequest(
            id=request_id, method="prompt",
            params={"prompt": prompt, "session_id": session_id, **params}), self.client)
        return session_id

    async def call(self, method: str, params: dict[str, Any] | None = None, *,
                   request_id: str | None = None, client: Any = None) -> dict[str, Any]:
        """Send one RPC; return its reply (``result.content`` parsed) or its error."""
        target = client or self.client
        rid = request_id or f"{method}-{next(_ids)}"
        before = len(target.sent)
        await self.server.handlers[method](
            IncomingRequest(id=rid, method=method, params=params or {}), target)
        for message in target.sent[before:]:
            if message.get("id") == rid and message.get("type") in {"result", "error"}:
                if message["type"] == "error":
                    return {"error": message["error"]}
                content = message["result"].get("content", "")
                try:
                    return json.loads(content) if content else {}
                except json.JSONDecodeError:
                    return {"content": content}
        raise AssertionError(f"{method} sent no reply")

    async def wait_for(self, predicate: Callable[[], bool], timeout: float = 5.0) -> None:
        deadline = asyncio.get_running_loop().time() + timeout
        while not predicate():
            if asyncio.get_running_loop().time() > deadline:
                raise TimeoutError("condition not reached")
            await asyncio.sleep(0.01)

    def completed(self, request_id: str) -> bool:
        return any(m.get("id") == request_id and m.get("type") == "status"
                   and m.get("status") == "complete" for m in self.client.sent)

    def sent_for(self, request_id: str, kind: str | None = None) -> list[dict[str, Any]]:
        return [m for m in self.client.sent
                if m.get("id") == request_id and (kind is None or m.get("type") == kind)]


_ids = itertools.count(1)
