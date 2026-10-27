"""Lead + workers: the agent splits a task, starts child agents and collects their answers.

``delegate`` starts one child run at once and returns its id; ``collect`` waits for the
caller's own children and returns each final answer, or the state a child is in when the wait
ends (``needs_you`` while it waits on an approval card, ``failed``, ``stopped``, still working).

The lead is a chat prompt (its children carry ``lead_session``) or a run (``parent``). A child
gets the lead's mode, model, thinking and workspace and nothing more: it is an ordinary run
under every rule a chat has, and its approval cards go to the lead's app connection. Depth is
1: a child can't start agents. At most ``max_live`` children of one lead work at once (the
governor's baseline) and ``max_total`` in all; the daily spend cap applies. The agent writes
the child's task, so the task is untrusted text: it never grants anything.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Any, Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.runs import (
    RunManagerPort, RunNotFoundError, TooManyRunsError,
)
from agent_host.contracts.ports.spend import SpendGatePort
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.runs import (
    DEFAULT_WORKSPACE_ID, MAX_TASK_CHARS, RunBudget, RunId, RunSpec, is_run_id,
)
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.reliability import exempt_from_prompt_timeout

DELEGATION_TOOLS: Final = frozenset({"delegate", "collect"})
MAX_LIVE_CHILDREN: Final = 6
MAX_TOTAL_CHILDREN: Final = 24
DEFAULT_COLLECT_S: Final = 600
MAX_COLLECT_S: Final = 1_800
ANSWER_CHARS: Final = 8_000
TOTAL_ANSWER_CHARS: Final = 32_000
_log = logging.getLogger(__name__)


@dataclass(frozen=True)
class DelegationCaller:
    """Who is calling: the prompt's request id (a run's, or a chat's), its session and the
    app connection its cards go to."""

    request_id: str
    session_id: str
    client: object | None
    mode: ExecutionMode
    model: str | None = None
    deep_think: bool = False
    # The workspace the prompt is bound to (its access mode applies), or None when unbound.
    workspace_id: str | None = None


def _digest(text: str) -> str:
    return "sha256:" + hashlib.sha256(text.encode("utf-8")).hexdigest()[:32]


def _fail(message: str) -> dict[str, Any]:
    return {"ok": False, "error": message}


class DelegationService:
    def __init__(self, runs: RunManagerPort, *, run_id_of: Callable[[str], RunId | None],
                 spend: SpendGatePort | None, clock: Clock,
                 audit: Callable[[str, dict[str, Any]], None] | None = None,
                 max_live: int = MAX_LIVE_CHILDREN, max_total: int = MAX_TOTAL_CHILDREN,
                 answer_chars: int = ANSWER_CHARS,
                 total_answer_chars: int = TOTAL_ANSWER_CHARS) -> None:
        self._runs, self._run_id_of, self._spend = runs, run_id_of, spend
        self._clock, self._audit = clock, audit
        self._max_live, self._max_total = max_live, max_total
        self._answer_chars, self._total_chars = answer_chars, total_answer_chars
        self._children: dict[str, list[RunId]] = {}
        self._lead_of: dict[str, str] = {}

    # -- reading ----------------------------------------------------------------------------

    def lead_of(self, run_id: str) -> str | None:
        """``run:<id>`` or ``chat:<session>`` for a run this service started."""
        return self._lead_of.get(run_id)

    def children_of(self, lead_key: str) -> tuple[RunId, ...]:
        return tuple(self._children.get(lead_key, ()))

    # -- tools ------------------------------------------------------------------------------

    async def handle(self, name: str, arguments: Mapping[str, Any],
                     caller: DelegationCaller) -> dict[str, Any]:
        if name == "delegate":
            return await self.delegate(arguments, caller)
        if name == "collect":
            return await self.collect(arguments, caller)
        return _fail(f"Unknown tool {name}.")

    def _lead(self, caller: DelegationCaller) -> tuple[str, RunId | None] | dict[str, Any]:
        lead_run = self._run_id_of(caller.request_id)
        if lead_run is None:
            return f"chat:{caller.session_id}", None
        try:
            spec = self._runs.get(lead_run).spec
        except RunNotFoundError:
            return _fail("This run is no longer known, so it can't start agents.")
        if spec.parent is not None or spec.lead_session is not None \
                or lead_run in self._lead_of:
            return _fail("Agents started by another agent can't start agents of their own. "
                         "Do this part yourself.")
        return f"run:{lead_run}", lead_run

    async def delegate(self, arguments: Mapping[str, Any],
                       caller: DelegationCaller) -> dict[str, Any]:
        lead = self._lead(caller)
        if isinstance(lead, dict):
            return lead
        lead_key, lead_run = lead
        task = arguments.get("task")
        if not isinstance(task, str) or not task.strip() or len(task) > MAX_TASK_CHARS:
            return _fail(f"task must be 1 to {MAX_TASK_CHARS} characters.")
        task = task.strip()
        try:
            budget = RunBudget.from_wire(arguments.get("budget"))
        except ValueError as exc:
            return _fail(f"budget is invalid: {exc}.")
        if caller.mode is ExecutionMode.PLAN:
            return _fail("Agents can't be started in Plan mode.")
        if lead_run is None and caller.workspace_id is None:
            # An unbound prompt never borrows a workspace's looser mode, but an agent is always
            # bound to one, so it could get more access than its lead.
            return _fail("This chat isn't in a workspace, so it can't start agents. "
                         "Do the work yourself.")
        children = self._children.get(lead_key, [])
        live = sum(1 for child in children if not self._ended(child))
        if live >= self._max_live:
            return _fail(f"At most {self._max_live} agents can work for one task at once. "
                         "Collect the ones you started before starting more.")
        if len(children) >= self._max_total:
            return _fail(f"At most {self._max_total} agents can be started for one task.")
        if lead_run is not None:
            bounded = self._within_lead(budget, lead_run)
            if bounded is None:
                return _fail("This run's budget is used up, so it can't start more agents.")
            budget = bounded
        if self._spend is not None:
            check = self._spend.check()
            if not check.allowed:
                return _fail("Today's spend limit is reached, so no agent can start. Tell the "
                             "owner; they can raise the limit.")
        try:
            spec = self._child_spec(task, budget, caller, lead_run)
        except ValueError as exc:
            return _fail(f"The agent couldn't be set up: {exc}.")
        try:
            run_id = await self._runs.start(spec, client=caller.client)
        except TooManyRunsError as exc:
            return _fail(f"{exc}. Collect some agents first.")
        self._children.setdefault(lead_key, []).append(run_id)
        self._lead_of[run_id] = lead_key
        self._record("mission.delegate", {
            "lead": "chat" if lead_run is None else "run", "lead_run_id": lead_run,
            "run_id": run_id, "task_digest": _digest(task)})
        return {"ok": True, "run_id": run_id, "task": task[:200], "state": "queued",
                "note": "The agent is working on its own. Call collect with its id to get "
                        "its answer."}

    def _child_spec(self, task: str, budget: RunBudget, caller: DelegationCaller,
                    lead_run: RunId | None) -> RunSpec:
        if lead_run is None:
            return RunSpec(task=task, workspace_id=caller.workspace_id or DEFAULT_WORKSPACE_ID,
                           mode=caller.mode,
                           budget=budget, model=caller.model, deep_think=caller.deep_think,
                           lead_session=caller.session_id)
        lead = self._runs.get(lead_run).spec
        return RunSpec(task=task, workspace_id=lead.workspace_id, mode=lead.mode,
                       skills=lead.skills, skill_mode=lead.skill_mode, budget=budget,
                       parent=lead_run, model=lead.model, deep_think=lead.deep_think)

    def _within_lead(self, requested: RunBudget, lead_run: RunId) -> RunBudget | None:
        """Each of the lead's caps bounds the child at what the lead has left after its own
        use and what its other agents spent so far; a requested cap can only tighten it.
        None when the lead has used up a cap. (Time runs in parallel, so only the lead's own
        elapsed time counts against ``max_seconds``.)"""
        snap = self._runs.get(lead_run)
        caps = snap.spec.budget
        sibling_tokens = sibling_cost = 0.0
        for child in self._children.get(f"run:{lead_run}", ()):
            try:
                sibling = self._runs.get(child)
            except RunNotFoundError:
                continue
            sibling_tokens += sibling.tokens
            sibling_cost += sibling.cost_usd
        used = {"max_tokens": snap.tokens + sibling_tokens,
                "max_seconds": max(0, self._clock.wall_ms() - snap.started_ms) / 1000,
                "max_cost_usd": snap.cost_usd + sibling_cost}
        merged: dict[str, float | int | None] = {}
        for name, spent in used.items():
            cap, asked = getattr(caps, name), getattr(requested, name)
            if cap is None:
                merged[name] = asked
                continue
            left = cap - spent
            if left <= 0:
                return None
            bound = left if asked is None else min(asked, left)
            merged[name] = round(bound, 6) if name == "max_cost_usd" else max(1, int(bound))
        return RunBudget(**merged)  # type: ignore[arg-type]

    async def collect(self, arguments: Mapping[str, Any],
                      caller: DelegationCaller) -> dict[str, Any]:
        lead = self._lead_key_for_collect(caller)
        ids = arguments.get("ids")
        if not isinstance(ids, list) or not ids or len(ids) > self._max_total:
            return _fail(f"ids must list 1 to {self._max_total} agent ids.")
        mine = set(self._children.get(lead, ()))
        if not all(isinstance(i, str) and is_run_id(i) and i in mine for i in ids):
            return _fail("collect only reads agents you started in this conversation.")
        timeout = arguments.get("timeout_s", DEFAULT_COLLECT_S)
        if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) \
                or not 0 < timeout <= MAX_COLLECT_S:
            return _fail(f"timeout_s must be 1 to {MAX_COLLECT_S}.")
        unique = list(dict.fromkeys(RunId(i) for i in ids))
        books = {run_id: RunFactsBook(max_ended=1) for run_id in unique}
        followers = [asyncio.ensure_future(self._follow(run_id, books[run_id]))
                     for run_id in unique]
        try:
            with exempt_from_prompt_timeout():
                await asyncio.wait(followers, timeout=float(timeout))
        finally:
            for follower in followers:
                follower.cancel()
            await asyncio.gather(*followers, return_exceptions=True)
        per_child = max(1, min(self._answer_chars, self._total_chars // len(unique)))
        results = [self._result(run_id, books[run_id], per_child) for run_id in unique]
        pending = sum(1 for r in results if r["state"] not in {"done", "failed", "stopped"})
        reply: dict[str, Any] = {"ok": True, "results": results, "pending": pending}
        if pending:
            reply["note"] = ("Some agents are still working or waiting for the owner (needs_you "
                             "means an approval card is waiting). Tell the owner, or call "
                             "collect again later.")
        return reply

    def _lead_key_for_collect(self, caller: DelegationCaller) -> str:
        lead_run = self._run_id_of(caller.request_id)
        return f"chat:{caller.session_id}" if lead_run is None else f"run:{lead_run}"

    async def _follow(self, run_id: RunId, book: RunFactsBook) -> None:
        async for event in self._runs.subscribe(run_id):
            book.on_event(event)

    def _result(self, run_id: RunId, book: RunFactsBook, chars: int) -> dict[str, Any]:
        try:
            snap = self._runs.get(run_id)
        except RunNotFoundError:
            return {"run_id": run_id, "task": "", "state": "stopped", "answer": "",
                    "answer_truncated": False, "reason": "The agent is no longer known.",
                    "error": None}
        facts = book.get(run_id)
        answer = "" if facts is None else facts.answer.strip()
        return {"run_id": run_id, "task": snap.spec.task[:200], "state": snap.state.value,
                "answer": answer[:chars],
                "answer_truncated": len(answer) > chars or bool(facts and facts.answer_truncated),
                "reason": snap.reason, "error": snap.error}

    # -- internals --------------------------------------------------------------------------

    def _ended(self, run_id: RunId) -> bool:
        try:
            return self._runs.get(run_id).state.is_terminal
        except RunNotFoundError:
            return True

    def _record(self, event: str, data: dict[str, Any]) -> None:
        if self._audit is None:
            return
        try:
            self._audit(event, data)
        except Exception:
            _log.warning("audit write failed for %s", event)

