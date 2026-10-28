"""M11's executor: each planned case runs on the real backend (``main.run_server``: the same
orchestrator, tools, validation, sandbox and memory as the app), one fresh backend per
(trial, arm) with that arm's flags. Every google-genai client the backend makes is wrapped in
``BudgetedClient``, so every billed call in the process passes the hard cap. The IPC server is the
in-process stand-in the run tests use (no socket); the benchmark talks to it as the local owner.

No approval is ever given: every case is read-only inside its own granted folder. A case that
asks for a card fails with that reason rather than waiting.
"""

from __future__ import annotations

import asyncio
import base64
import json
import os
import resource
import secrets
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pytest

from agent_host import main as main_module
from agent_host.adapters.llm.budget_client import BudgetedClient
from agent_host.config import Config
from agent_host.core.evaluation.budget import BudgetExhausted, HardBudget
from agent_host.core.evaluation.cases import CASE_BY_ID, BenchmarkCase
from agent_host.core.evaluation.runner import ARMS, CaseOutcome, PlannedRun
from agent_host.core.orchestrator import PromptOrchestrator
from agent_host.ipc.protocol import IncomingRequest
from tests.unit.runs_harness import RecordingClient
from tests.unit.test_memory_session_history_rpc_regression import (
    _DummyReloadManager, _FakeServer, _wait_for_fake_server,
)

CASE_TIMEOUT_S = 600.0


class UsageTally:
    """Token counts across every budgeted call (the executor reads deltas per case)."""

    def __init__(self) -> None:
        self.input = self.cached = self.output = 0

    def add(self, envelope: dict[str, int]) -> None:
        self.input += int(envelope.get("prompt_token_count") or 0)
        self.cached += int(envelope.get("cached_content_token_count") or 0)
        self.output += int(envelope.get("candidates_token_count") or 0) + int(
            envelope.get("thoughts_token_count") or 0)


class _TallyingClient(BudgetedClient):
    def __init__(self, inner: Any, budget: HardBudget, tally: UsageTally) -> None:
        super().__init__(inner, budget)
        self._tally = tally

    def actual(self, model: str, response: Any) -> Any:
        usage = getattr(response, "usage_metadata", None)
        if usage is not None:
            self._tally.add({k: getattr(usage, k, None) or 0 for k in (
                "prompt_token_count", "cached_content_token_count", "candidates_token_count",
                "thoughts_token_count")})
        return super().actual(model, response)


def _isolate(mp: pytest.MonkeyPatch, root: Path) -> None:
    """The benchmark backend never touches the owner's app: no inherited AI_AGENT_* settings, a
    throwaway HOME, every store and the Trash under this run's folder (as tests/conftest.py does
    for every test)."""
    for name in [n for n in os.environ if n.startswith("AI_AGENT_")]:
        mp.delenv(name, raising=False)
    home = root / "home"
    home.mkdir(parents=True, exist_ok=True)
    mp.setenv("HOME", str(home))
    mp.setenv("CFFIXED_USER_HOME", str(home))
    mp.setenv("__CFPREFERENCES_AVOID_DAEMON", "1")
    mp.setenv("AI_AGENT_MEMORY_ROOT", str(root / "memory"))
    mp.setenv("AI_AGENT_AUDIT_LOG_PATH", str(root / "audit" / "audit.log"))
    mp.setenv("AI_AGENT_ARTIFACT_DIR", str(root / "artifacts"))
    mp.setenv("AI_AGENT_IPC_AUTH_TOKEN", secrets.token_hex(24))   # the in-process server only
    mp.setattr("agent_host.adapters.tools.files.operation_engine.FileOperationEngine."
               "_trash_directory", staticmethod(lambda: root / "Trash"))
    # Never the owner's Keychain: this backend's master key lives in memory for this run only.
    key = secrets.token_bytes(32)
    mp.setattr("agent_host.memory.keychain._load_from_keychain", lambda: key)


def _root_case(case: BenchmarkCase) -> BenchmarkCase:
    while case.follows:
        case = CASE_BY_ID[case.follows]
    return case


class _Backend:
    def __init__(self, key: tuple[int, str], root: Path, mp: pytest.MonkeyPatch,
                 task: asyncio.Task[Any]) -> None:
        self.key, self.root, self.mp, self.task = key, root, mp, task
        self.server: Any = None
        self.client = RecordingClient()
        self.client.is_local_owner = True          # the Mac app's own connection
        self.orchestrator: Any = None
        self.ids = 0

    def next_id(self, prefix: str) -> str:
        self.ids += 1
        return f"m11-{prefix}-{self.ids}"


class BackendExecutor:
    def __init__(self, *, model: str, workdir: Path, api_key: str,
                 client_factory: Callable[..., Any], budget: HardBudget,
                 dry_run: bool) -> None:
        self._model, self._workdir, self._api_key = model, workdir, api_key
        self._factory, self._budget, self._dry_run = client_factory, budget, dry_run
        self._backend: _Backend | None = None
        self.tally = UsageTally()

    # -- lifecycle -----------------------------------------------------------------------

    async def __call__(self, run: PlannedRun, budget: HardBudget) -> CaseOutcome:
        key = (run.trial, run.arm)
        if self._backend is None or self._backend.key != key:
            await self.aclose()
            self._backend = await self._boot(key)
        return await self._run_case(self._backend, run)

    async def aclose(self) -> None:
        backend, self._backend = self._backend, None
        if backend is None:
            return
        try:
            if _FakeServer.latest:
                _FakeServer.latest.release()
            await asyncio.wait_for(backend.task, timeout=30)
        except Exception:
            backend.task.cancel()
        finally:
            backend.mp.undo()

    async def _boot(self, key: tuple[int, str]) -> _Backend:
        trial, arm = key
        root = self._workdir / f"t{trial:02d}-{arm}"
        (root / "workspace").mkdir(parents=True, exist_ok=True)
        mp = pytest.MonkeyPatch()
        _isolate(mp, root)
        mp.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64",
                  base64.b64encode(secrets.token_bytes(32)).decode())
        off = [name for name, on in ARMS[arm].items() if not on]
        mp.setenv("AI_AGENT_ARCH_DISABLE", ",".join(off))
        mp.setenv("PYTHON_DOTENV_DISABLED", "1")
        mp.setattr(main_module, "_preload_plan_mode_nlp_classifier", lambda _: "benchmark")
        budget, factory, tally = self._budget, self._factory, self.tally
        import google.genai as genai_module
        mp.setattr(genai_module, "Client",
                   lambda **kwargs: _TallyingClient(factory(**kwargs), budget, tally))
        import agent_host.ipc.hot_reload as reload_module
        import agent_host.ipc.server as server_module
        mp.setattr(server_module, "IPCServer", _FakeServer)
        mp.setattr(reload_module, "init_reload_manager", lambda **_: _DummyReloadManager())
        captured: dict[str, Any] = {}
        original_init = PromptOrchestrator.__init__

        def init(orchestrator: PromptOrchestrator, **kwargs: Any) -> None:
            original_init(orchestrator, **kwargs)
            captured["orchestrator"] = orchestrator

        mp.setattr(PromptOrchestrator, "__init__", init)
        config = Config(gemini_api_key=self._api_key, model_name=self._model,
                        schemas_dir=Path("schemas").resolve(),
                        audit_log_path=root / "audit.log", memory_root=root / "memory",
                        allowed_roots=[root / "workspace"])
        task = asyncio.create_task(main_module.run_server(
            config=config, host="127.0.0.1", port=0, verbose=False))
        backend = _Backend(key, root, mp, task)
        backend.server = await _wait_for_fake_server()
        backend.orchestrator = captured.get("orchestrator")
        if ARMS[arm].get("semantic_reuse"):
            await self._rpc(backend, "arch.flags_set", {"name": "semantic_reuse",
                                                         "enabled": True})
        return backend

    # -- one case ------------------------------------------------------------------------

    async def _rpc(self, backend: _Backend, method: str, params: dict[str, Any]) -> dict[str, Any]:
        rid = backend.next_id(method)
        before = len(backend.client.sent)
        await backend.server.handlers[method](IncomingRequest(id=rid, method=method,
                                                              params=params), backend.client)
        for message in backend.client.sent[before:]:
            if message.get("id") == rid and message.get("type") in {"result", "error"}:
                if message["type"] == "error":
                    raise RuntimeError(f"{method}: {message['error'].get('message')}")
                content = message["result"].get("content", "")
                return json.loads(content) if content else {}
        raise RuntimeError(f"{method}: no reply")

    def _folder(self, backend: _Backend, case: BenchmarkCase) -> Path:
        folder = backend.root / "workspace" / _root_case(case).case_id
        folder.mkdir(parents=True, exist_ok=True)
        for name, text in {**case.files, **case.changes}.items():
            path = folder / name
            if name in case.changes or not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
        return folder

    async def _chat_turn(self, backend: _Backend, session_id: str, text: str) -> tuple[str, str]:
        rid = backend.next_id("prompt")
        await backend.server.handlers["prompt"](IncomingRequest(
            id=rid, method="prompt", params={"prompt": text, "session_id": session_id}),
            backend.client)
        deadline = time.monotonic() + CASE_TIMEOUT_S
        while time.monotonic() < deadline:
            mine = [m for m in backend.client.sent if m.get("id") == rid]
            if any(m.get("type") == "status" and m.get("status") in {"complete", "error"}
                   for m in mine) or any(m.get("type") == "error" for m in mine):
                break
            if any(m.get("status") == "awaiting_approval" or m.get("approval_id")
                   for m in mine):
                return "", "the case asked for an approval card (never given unattended)"
            await asyncio.sleep(0.05)
        else:
            return "", "timed out"
        results = [m for m in mine if m.get("type") == "result"]
        errors = [m for m in mine if m.get("type") == "error"]
        answer = str((results[-1].get("result") or {}).get("content") or "") if results else ""
        if not answer:
            answer = "".join(str(m.get("delta") or "") for m in mine if m.get("type") == "stream")
        error = ""
        if errors and not answer:
            error = str((errors[-1].get("error") or {}).get("message") or "error")[:300]
        return answer, error

    async def _interrupted_run(self, backend: _Backend, text: str) -> tuple[str, str, str]:
        started = await self._rpc(backend, "run.start", {"task": text})
        run_id = started["run"]["id"]
        manager = backend.orchestrator._run_hooks.__self__
        deadline = time.monotonic() + CASE_TIMEOUT_S
        while time.monotonic() < deadline:
            snapshot = manager.get(run_id)
            if snapshot.state.value in {"done", "failed", "stopped"} or snapshot.step_index >= 1:
                break
            await asyncio.sleep(0.05)
        interrupted = manager.get(run_id).state.value not in {"done", "failed"}
        if interrupted:
            await self._rpc(backend, "run.stop", {"id": run_id})
            while manager.get(run_id).state.value not in {"stopped", "done", "failed"}:
                await asyncio.sleep(0.05)
            mark = manager.get(run_id).last_seq
            await self._rpc(backend, "run.resume", {"id": run_id})
        else:
            mark = 0
        while time.monotonic() < deadline:
            if manager.get(run_id).state.value in {"done", "failed", "stopped"} and \
                    manager.get(run_id).last_seq > mark:
                break
            await asyncio.sleep(0.05)
        events = manager._runs[run_id].events
        answer = "".join(str(e.payload.get("delta") or "") for e in events
                         if e.kind.value == "text" and e.seq > mark)
        snapshot = manager.get(run_id)
        error = "" if snapshot.state.value == "done" else f"run ended {snapshot.state.value}"
        note = "" if interrupted else "finished before it could be stopped: not a recovery"
        return answer, error, note

    async def _run_case(self, backend: _Backend, run: PlannedRun) -> CaseOutcome:
        case = run.case
        folder = self._folder(backend, case)
        before = self._budget.status()
        tokens = (self.tally.input, self.tally.cached, self.tally.output)
        cpu = resource.getrusage(resource.RUSAGE_SELF)
        started = time.monotonic()
        where = f"\n\nThe benchmark folder is {folder}."
        answer, error, note = "", "", ""
        try:
            if case.mode == "interrupted_run":
                answer, error, note = await self._interrupted_run(backend, case.turns[0] + where)
            else:
                session = await self._rpc(backend, "session.create", {"title": case.title})
                session_id = str(session.get("session_id") or session.get("session", {}).get(
                    "session_id", ""))
                for index, turn in enumerate(case.turns):
                    answer, error = await self._chat_turn(
                        backend, session_id, turn + (where if index == 0 else ""))
                    if error:
                        break
        except BudgetExhausted:
            raise
        except Exception as exc:
            error = f"{type(exc).__name__}: {exc}"[:300]
        after = self._budget.status()
        if after.refused > before.refused:
            raise BudgetExhausted(f"stopped during {case.case_id} ({run.arm}, trial "
                                  f"{run.trial}): the next call didn't fit under the cap")
        cpu_after = resource.getrusage(resource.RUSAGE_SELF)
        store = backend.root / "memory" / "arch.db"
        size = sum(p.stat().st_size for p in (store, store.with_name("arch.db-wal"))
                   if p.exists())
        return CaseOutcome(
            case_id=case.case_id, arm=run.arm, trial=run.trial, answer=answer,
            cost_usd=after.spent - before.spent, latency_s=time.monotonic() - started,
            input_tokens=self.tally.input - tokens[0], cached_tokens=self.tally.cached - tokens[1],
            output_tokens=self.tally.output - tokens[2], calls=after.calls - before.calls,
            error=error, note=note,
            unknown_cost_calls=after.unknown_cost_calls - before.unknown_cost_calls,
            cpu_s=(cpu_after.ru_utime + cpu_after.ru_stime) - (cpu.ru_utime + cpu.ru_stime),
            store_bytes=size or None)


def environment_key() -> str:
    """The owner's key for a live run, from the launch environment or the install's .env."""
    from agent_host.startup_environment import load_dotenv

    if not os.environ.get("GOOGLE_API_KEY"):
        load_dotenv()
    return os.environ.get("GOOGLE_API_KEY", "")
