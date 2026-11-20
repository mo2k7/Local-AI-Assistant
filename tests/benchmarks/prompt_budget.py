"""Per-turn prompt size on the real backend (owner, 2026-10-27: "it takes ages calling tools";
a trivial chat turn used 40.1K input tokens). The real run_server, orchestrator, tools, memory
and context assembly; google-genai is a recording stand-in that can also call tools. Each model
call is measured: system instruction, tool declarations and contents (characters / 4), and the
prefix it shares with the previous call (Gemini's implicit cache reuses a request's prefix).

    poetry run python -m tests.benchmarks.prompt_budget        # prints the table, offline
"""

from __future__ import annotations

import asyncio
import json
import tempfile
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path
from typing import Any

from google.genai import types

from agent_host.core.evaluation.budget import HardBudget
from tests.benchmarks.m11.backend import BackendExecutor
from tests.benchmarks.m11.mock_genai import MockGenAI, _latest_user_text, _text

TRIVIAL = "Remember: I'm vegetarian and I prefer answers as tables"
FOLLOW_UP = "Suggest one museum in Porto"
CSV_TASK = "What are the total sales per region in sales.csv?"


@dataclass(frozen=True)
class CallSize:
    system: int
    tools: int
    contents: int
    shared: int                  # prefix shared with the previous call (cache-eligible)
    tool_count: int

    @property
    def total(self) -> int:
        return self.system + self.tools + self.contents


class RecordingGenAI(MockGenAI):
    """``scripts``: prompt needle -> the tool calls to make, in order, before the final text."""

    def __init__(self, *, scripts: dict[str, list[tuple[str, dict[str, Any]]]] | None = None,
                 **kwargs: Any) -> None:
        super().__init__(**kwargs)
        self.sizes: list[CallSize] = []
        self._scripts = scripts or {}
        self._last_text = ""
        self.workspace = ""          # filled in after boot: "{workspace}" in script arguments

    def _record(self, contents: Any, config: Any) -> None:
        system = _text(getattr(config, "system_instruction", None))
        tools_obj = getattr(config, "tools", None)
        tools = _text(tools_obj)
        body = _text(contents)
        text = system + tools + body
        shared = 0
        for a, b in zip(self._last_text, text):
            if a != b:
                break
            shared += 1
        self._last_text = text
        count = sum(len(getattr(t, "function_declarations", None) or []) for t in tools_obj or [])
        self.sizes.append(CallSize(len(system) // 4, len(tools) // 4, len(body) // 4,
                                   shared // 4, count))

    def _next_call(self, contents: Any) -> types.Part | None:
        latest = _latest_user_text(contents)
        for needle, calls in self._scripts.items():
            if needle in latest:
                done = sum(1 for c in list(contents or []) for p in (getattr(c, "parts", None) or [])
                           if getattr(p, "function_response", None) is not None)
                if done < len(calls):
                    name, args = calls[done]
                    args = {k: v.replace("{workspace}", self.workspace) if isinstance(v, str)
                            else v for k, v in args.items()}
                    return types.Part(function_call=types.FunctionCall(name=name, args=args))
        return None

    def _generate(self, *, model: str, contents: Any, config: Any = None, **_kw: Any) -> Any:
        self._record(contents, config)
        call = self._next_call(contents)
        if call is not None:
            usage = self._usage(contents, config, "x")
            return types.GenerateContentResponse(candidates=[types.Candidate(
                content=types.Content(role="model", parts=[call]),
                finish_reason=types.FinishReason.STOP)], usage_metadata=usage)
        return super()._generate(model=model, contents=contents, config=config)

    def _stream(self, *, model: str, contents: Any, config: Any = None, **_kw: Any) -> Any:
        call = self._next_call(contents)
        if call is not None:
            self._record(contents, config)
            usage = self._usage(contents, config, "x")
            yield types.GenerateContentResponse(candidates=[types.Candidate(
                content=types.Content(role="model", parts=[call]),
                finish_reason=types.FinishReason.STOP)], usage_metadata=usage)
            return
        self._record(contents, config)
        yield from super()._stream(model=model, contents=contents, config=config)


async def measure(turns: list[str], *, scripts: dict[str, list[tuple[str, dict[str, Any]]]],
                  files: dict[str, str] | None = None,
                  answers: dict[str, str] | None = None) -> list[tuple[str, list[CallSize]]]:
    """Runs ``turns`` in one chat on a fresh, isolated backend; returns each turn's calls."""
    clients: list[RecordingGenAI] = []

    def factory(**kwargs: Any) -> RecordingGenAI:
        client = RecordingGenAI(scripts=scripts, answers=answers, **kwargs)
        clients.append(client)
        return client

    out: list[tuple[str, list[CallSize]]] = []
    with tempfile.TemporaryDirectory() as tmp:
        executor = BackendExecutor(model="gemini-3.6-flash", workdir=Path(tmp), api_key="dry-run",
                                   client_factory=factory, budget=HardBudget(Decimal("15")),
                                   dry_run=True)
        backend = await executor._boot((1, "C"))
        try:
            for client in clients:
                client.workspace = str(backend.root / "workspace")
            for name, text in (files or {}).items():
                (backend.root / "workspace" / name).write_text(text, encoding="utf-8")
            session = await executor._rpc(backend, "session.create", {"title": "budget"})
            session_id = str(session.get("session_id") or session.get("id") or "")
            for turn in turns:
                before = sum(len(c.sizes) for c in clients)
                await executor._chat_turn(backend, session_id, turn)
                sizes = [s for c in clients for s in c.sizes][before:]
                out.append((turn, sizes))
        finally:
            executor._backend = backend
            await executor.aclose()
    return out


def scenario() -> tuple[list[str], dict[str, list[tuple[str, dict[str, Any]]]], dict[str, str]]:
    sales = "region,amount\n" + "\n".join(f"{('North', 'South', 'East')[i % 3]},{i * 7 % 500}"
                                          for i in range(1, 400))
    scripts = {CSV_TASK: [("files", {"action": "find", "query": "sales",
                                     "extensions": ["csv"]}),
                          ("files", {"action": "read", "path": "{workspace}/sales.csv"})]}
    return [TRIVIAL, FOLLOW_UP, CSV_TASK], scripts, {"sales.csv": sales}


def report(rows: list[tuple[str, list[CallSize]]]) -> str:
    lines = [f"{'turn':52} {'call':>4} {'system':>7} {'tools':>6} {'n':>3} {'contents':>8} "
             f"{'total':>7} {'cached':>7}"]
    for turn, sizes in rows:
        for i, s in enumerate(sizes, 1):
            lines.append(f"{turn[:52]:52} {i:>4} {s.system:>7,} {s.tools:>6,} {s.tool_count:>3} "
                         f"{s.contents:>8,} {s.total:>7,} {s.shared * 100 // max(1, s.total):>6}%")
    return "\n".join(lines)


def long_chat() -> tuple[list[str], dict[str, str]]:
    """Twelve earlier exchanges with substantial answers, then a short follow-up."""
    topics = ["Lisbon", "Porto", "Seville", "Granada", "Valencia", "Bilbao", "Madrid",
              "Barcelona", "Coimbra", "Braga", "Faro", "Evora"]
    answer = ("Here is a three-day plan with markets, museums and vegetarian places, "
              "including timings, tram routes and booking tips. ") * 12
    turns = [f"Plan three vegetarian days in {city} for May" for city in topics]
    return [*turns, "Which of those had the best museums?"], {"vegetarian days": answer}


if __name__ == "__main__":
    async def _main() -> None:
        turns, scripts, files = scenario()
        rows = await measure(turns, scripts=scripts, files=files)
        print(report(rows))
        long_turns, answers = long_chat()
        long_rows = await measure(long_turns, scripts={}, answers=answers)
        print(report(long_rows[-3:]))
        print(json.dumps({"turns": len(rows)}))

    asyncio.run(_main())
