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
from collections import OrderedDict
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Any, Final

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.access import held_edits
from agent_host.contracts.ports.runs import (
    RunEndedError, RunManagerPort, RunNotFoundError, TooManyRunsError, UnknownQuestionError,
)
from agent_host.contracts.ports.spend import SpendGatePort
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.mission import HelperCaps
from agent_host.contracts.types.runs import (
    DEFAULT_WORKSPACE_ID, MAX_TASK_CHARS, RunBudget, RunEventKind, RunId, RunSpec, is_run_id,
)
from agent_host.core.mission.facts import RunFactsBook
from agent_host.core.reliability import exempt_from_prompt_timeout

DELEGATION_TOOLS: Final = frozenset({"delegate", "collect", "stop_agent", "agent_status"})
# Who stopped a helper, as its run's reason (fixed host text; the lead's own reason is audited
# by digest only and never shown as the owner's words).
STOPPED_BY_LEAD: Final = "Stopped by its lead agent"
STOPPED_TO_CONTINUE: Final = "Stopped by you: the lead went on without it"
STOPPED_BY_OWNER: Final = "Stopped by you"
STOPPED_WITH_CHAT: Final = "Stopped by you with its chat"
MAX_CANCEL_REASON_CHARS: Final = 300
MAX_LIVE_CHILDREN: Final = 6
MAX_TOTAL_CHILDREN: Final = 24
HELD_DELEGATE_TEXT: Final = ("A Best-of-N version works alone in its own copy, so it can't "
                              "start agents. Do this part yourself.")
# Per-request agent budget totals kept (a request older than the last 512 has long ended).
MAX_TRACKED_REQUESTS: Final = 512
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
                 total_answer_chars: int = TOTAL_ANSWER_CHARS,
                 caps: Callable[[], HelperCaps] | None = None) -> None:
        self._runs, self._run_id_of, self._spend = runs, run_id_of, spend
        self._clock, self._audit, self._caps = clock, audit, caps
        self._max_live, self._max_total = max_live, max_total
        self._answer_chars, self._total_chars = answer_chars, total_answer_chars
        self._children: dict[str, list[RunId]] = {}
        self._lead_of: dict[str, str] = {}
        # Chat request id -> caps granted ($), for the most recent requests only.
        self._granted: OrderedDict[str, float] = OrderedDict()
        # Agents cut short: "budget" (stopped at it) or "owner" (Continue without the rest).
        self._cut_short: dict[str, str] = {}
        self._watchers: set[asyncio.Task[None]] = set()
        # A lead's waiting collect, which the owner's "Continue without the rest" ends early.
        self._waiting: dict[str, asyncio.Event] = {}

    # -- reading ----------------------------------------------------------------------------

    def lead_of(self, run_id: str) -> str | None:
        """``run:<id>`` or ``chat:<session>`` for a run this service started."""
        return self._lead_of.get(run_id)

    def children_of(self, lead_key: str) -> tuple[RunId, ...]:
        return tuple(self._children.get(lead_key, ()))

    def member(self, caller: DelegationCaller) -> tuple[str, str] | None:
        """The caller's team (its lead's key) and who it is in it: ``"lead"`` or its own run
        id. None for a prompt that neither started agents nor was started as one."""
        run = self._run_id_of(caller.request_id)
        if run is not None and run in self._lead_of:
            return self._lead_of[run], run
        lead = f"chat:{caller.session_id}" if run is None else f"run:{run}"
        return (lead, "lead") if self._children.get(lead) else None

    # -- tools ------------------------------------------------------------------------------

    async def handle(self, name: str, arguments: Mapping[str, Any],
                     caller: DelegationCaller) -> dict[str, Any]:
        if name == "delegate":
            return await self.delegate(arguments, caller)
        if name == "collect":
            return await self.collect(arguments, caller)
        if name == "stop_agent":
            return await self.cancel(arguments, caller)
        if name == "agent_status":
            return self.status(arguments, caller)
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
        if held_edits():   # the bound flag, not the spec: no path into a child skips it
            return _fail(HELD_DELEGATE_TEXT)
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
        caps = self._caps() if self._caps is not None else None
        if lead_run is None and caps is not None and caps.agents_off:
            # A $0 agent budget is the owner's choice: no helpers, before anything is spent.
            return _fail("Helper agents are turned off by the owner's budget. Do this work "
                         "yourself.")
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
        else:
            capped = self._within_chat_caps(budget, caller.request_id)
            if isinstance(capped, dict):
                return capped
            budget = capped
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
        if lead_run is None and budget.max_cost_usd is not None:
            self._granted[caller.request_id] = (self._granted.pop(caller.request_id, 0.0)
                                                + budget.max_cost_usd)
            while len(self._granted) > MAX_TRACKED_REQUESTS:
                self._granted.popitem(last=False)
        self._watch_budget(run_id)
        self._record("mission.delegate", {
            "lead": "chat" if lead_run is None else "run", "lead_run_id": lead_run,
            "run_id": run_id, "task_digest": _digest(task)})
        return {"ok": True, "run_id": run_id, "task": task[:200], "state": "queued",
                "cap_usd": budget.max_cost_usd,
                "note": "The agent is working on its own. Call collect with its id to get "
                        "its answer."}

    def _within_chat_caps(self, requested: RunBudget,
                          request_id: str) -> RunBudget | dict[str, Any]:
        """A chat's agent spends at most the per-agent cap, and all the agents of one chat
        request together at most the per-request cap; a requested cap only tightens."""
        caps = self._caps() if self._caps is not None else None
        if caps is None:
            return requested
        bounds = [b for b in (requested.max_cost_usd, caps.per_helper_usd) if b is not None]
        if caps.per_request_usd is not None:
            left = round(caps.per_request_usd - self._granted.get(request_id, 0.0), 6)
            if left <= 0:
                return _fail(f"This request's agents already have its whole "
                             f"${caps.per_request_usd:.2f} budget. Collect them, or do the rest "
                             "yourself.")
            bounds.append(left)
        cost = round(min(bounds), 6) if bounds else None
        return RunBudget(max_tokens=requested.max_tokens, max_seconds=requested.max_seconds,
                         max_cost_usd=cost)

    def _watch_budget(self, run_id: RunId) -> None:
        """An agent that reaches its budget stops cleanly; collect reports it as cut short."""
        async def watch() -> None:
            capped = False
            async for event in self._runs.subscribe(run_id):
                if event.kind is RunEventKind.BUDGET:
                    capped = True
                elif event.kind is RunEventKind.QUESTION and capped:
                    capped = False
                    self._cut_short[run_id] = "budget"  # before Stop lands, so collect sees it
                    try:
                        await self._runs.answer(run_id, str(event.payload.get("question_id")),
                                                "Stop")
                    except UnknownQuestionError:      # the owner answered it first
                        self._cut_short.pop(run_id, None)
                    except (RunNotFoundError, RunEndedError):
                        return
        task = asyncio.ensure_future(watch())
        self._watchers.add(task)
        task.add_done_callback(self._watchers.discard)

    async def close(self) -> None:
        pending = [task for task in self._watchers if not task.done()]
        for task in pending:
            task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)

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
        followers = {asyncio.ensure_future(self._follow(run_id, books[run_id]))
                     for run_id in unique}
        early = self._waiting[lead] = asyncio.Event()
        woken = asyncio.ensure_future(early.wait())
        loop = asyncio.get_running_loop()
        deadline = loop.time() + float(timeout)
        try:
            with exempt_from_prompt_timeout():
                waiting = set(followers)
                while waiting and not early.is_set():
                    left = deadline - loop.time()
                    if left <= 0:
                        break
                    done, _ = await asyncio.wait(waiting | {woken}, timeout=left,
                                                 return_when=asyncio.FIRST_COMPLETED)
                    waiting -= done
        finally:
            if self._waiting.get(lead) is early:
                del self._waiting[lead]
            for task in (*followers, woken):
                task.cancel()
            await asyncio.gather(*followers, woken, return_exceptions=True)
        per_child = max(1, min(self._answer_chars, self._total_chars // len(unique)))
        results = [self._result(run_id, books[run_id], per_child) for run_id in unique]
        pending = sum(1 for r in results if r["state"] not in {"done", "failed", "stopped"})
        reply: dict[str, Any] = {"ok": True, "results": results, "pending": pending}
        if any(r.get("cut_short") == "budget" for r in results):
            reply["note"] = ("An agent marked cut_short reached its budget and was stopped: its "
                             "answer is partial. Say so when you use it.")
        if any(r.get("cut_short") == "owner" for r in results):
            reply["note"] = ("The owner went on without the agents marked cut_short: owner, and "
                             "they were stopped. Answer with what the others found, and say "
                             "which parts weren't finished.")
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
        result = {"run_id": run_id, "task": snap.spec.task[:200], "state": snap.state.value,
                  "answer": answer[:chars],
                  "answer_truncated": len(answer) > chars
                  or bool(facts and facts.answer_truncated),
                  "reason": snap.reason, "error": snap.error}
        if run_id in self._cut_short:
            result["cut_short"] = self._cut_short[run_id]
        return result

    # -- coordination: the lead's cancel/status, the owner's Continue without the rest -------

    def _mine(self, caller: DelegationCaller) -> tuple[str, list[RunId]]:
        lead = self._lead_key_for_collect(caller)
        return lead, list(self._children.get(lead, ()))

    async def cancel(self, arguments: Mapping[str, Any],
                     caller: DelegationCaller) -> dict[str, Any]:
        """Stop one of the caller's own agents. Anything else is refused, like collect."""
        lead, mine = self._mine(caller)
        run_id = arguments.get("id")
        if not isinstance(run_id, str) or not is_run_id(run_id) or run_id not in mine:
            return _fail("stop_agent only stops agents you started in this conversation.")
        reason = arguments.get("reason")
        if not isinstance(reason, str) or not reason.strip() \
                or len(reason) > MAX_CANCEL_REASON_CHARS:
            return _fail(f"reason must be 1 to {MAX_CANCEL_REASON_CHARS} characters.")
        if self._ended(RunId(run_id)):
            return {"ok": True, "run_id": run_id, "state": self._state_of(RunId(run_id)),
                    "stopped": False,
                    "note": "That agent had already ended. collect still returns its answer."}
        try:
            snap = await self._runs.stop(RunId(run_id), reason=STOPPED_BY_LEAD)
        except RunNotFoundError:
            return _fail("That agent is no longer known.")
        self._record("mission.helper_stop", {
            "by": "lead", "lead": lead.split(":", 1)[0], "run_id": run_id,
            "reason_digest": _digest(reason), "reason_chars": len(reason)})
        # Stop lands at the agent's next step boundary; until then it is stopping.
        state = snap.state.value if snap.state.is_terminal else "stopping"
        return {"ok": True, "run_id": run_id, "state": state, "stopped": True,
                "note": "Stopped. collect returns what it found so far."}

    def status(self, arguments: Mapping[str, Any], caller: DelegationCaller) -> dict[str, Any]:
        """Each of the caller's own agents: state, step, steps taken and spend."""
        _lead, mine = self._mine(caller)
        ids = arguments.get("ids")
        if ids is None:
            targets = mine
        elif isinstance(ids, list) and 0 < len(ids) <= self._max_total \
                and all(isinstance(i, str) and i in mine for i in ids):
            targets = list(dict.fromkeys(RunId(i) for i in ids))
        else:
            return _fail("agent_status only reads agents you started in this conversation.")
        agents = []
        for run_id in targets:
            try:
                snap = self._runs.get(run_id)
            except RunNotFoundError:
                continue
            end = snap.ended_ms if snap.ended_ms is not None else self._clock.wall_ms()
            agents.append({
                "run_id": run_id, "task": snap.spec.task[:200], "state": snap.state.value,
                "step": snap.step, "steps": snap.step_index + 1, "tokens": snap.tokens,
                "cost_usd": round(snap.cost_usd, 4), "cap_usd": snap.spec.budget.max_cost_usd,
                "approvals_waiting": snap.approvals_waiting,
                "elapsed_s": max(0, round((end - snap.started_ms) / 1000))})
        return {"ok": True, "agents": agents}

    async def stop_helpers(self, ids: list[str], *, with_chat: bool = False) -> int:
        """The owner's Stop on helpers (a card, Stop all, or their chat's Stop): only agents a
        lead started here, each audited. Returns how many were stopped."""
        stopped = 0
        for run_id in dict.fromkeys(ids):
            lead = self._lead_of.get(run_id)
            if lead is None or self._ended(RunId(run_id)):
                continue
            try:
                await self._runs.stop(RunId(run_id),
                                      reason=STOPPED_WITH_CHAT if with_chat else STOPPED_BY_OWNER)
            except RunNotFoundError:
                continue
            stopped += 1
            self._record("mission.helper_stop", {
                "by": "owner", "lead": lead.split(":", 1)[0], "run_id": run_id,
                "reason": "chat_stopped" if with_chat else "owner_stop"})
        return stopped

    def waiting_collects(self) -> int:
        return len(self._waiting)

    async def continue_without(self, ids: list[str]) -> int | None:
        """The owner's "Continue without the rest" on a waiting collect: its agents still going
        are stopped and marked cut short, then the collect returns. None when the ids aren't one
        lead's agents or that lead isn't waiting."""
        leads = {self._lead_of.get(run_id) for run_id in ids}
        if len(leads) != 1:
            return None
        lead = leads.pop()
        if lead is None or lead not in self._waiting:
            return None
        early = self._waiting[lead]
        still = [run_id for run_id in dict.fromkeys(ids)
                 if run_id in self._children.get(lead, ()) and not self._ended(RunId(run_id))]
        for run_id in still:
            self._cut_short[run_id] = "owner"
            try:
                await self._runs.stop(RunId(run_id), reason=STOPPED_TO_CONTINUE)
            except RunNotFoundError:
                continue
            self._record("mission.helper_stop", {
                "by": "owner", "lead": lead.split(":", 1)[0], "run_id": run_id,
                "reason": "continue_without"})
        early.set()
        return len(still)

    def _state_of(self, run_id: RunId) -> str:
        try:
            return self._runs.get(run_id).state.value
        except RunNotFoundError:
            return "stopped"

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



def collect_card(arguments: Mapping[str, Any],
                 result: Mapping[str, Any]) -> tuple[str, dict[str, Any]]:
    """The chat step for a successful ``collect``: its summary, and its card arguments with the
    ids of the agents stopped at their budget (the timeline labels those)."""
    results = list(result.get("results") or [])
    cut_short = [r.get("run_id") for r in results if r.get("cut_short")]
    budget = sum(1 for r in results if r.get("cut_short") == "budget")
    owner = sum(1 for r in results if r.get("cut_short") == "owner")
    summary = f"Collected {len(results)} agent{'s' if len(results) != 1 else ''}"
    if budget == 1:
        summary += ", 1 cut short by its budget"
    elif budget:
        summary += f", {budget} cut short by their budgets"
    if owner:
        summary += f", {owner} stopped when you went on without {'it' if owner == 1 else 'them'}"
    if result.get("pending"):
        summary += f", {result.get('pending')} still working or waiting"
    return summary, {**arguments, "cut_short": cut_short}
