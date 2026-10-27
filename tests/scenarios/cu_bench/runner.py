"""Run one scenario through the real live session, in one mode, and measure it."""

from __future__ import annotations

import asyncio
import copy
import json
import math
import time
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from agent_host.computer_use.guard import Guard, GuardVerdict
from agent_host.computer_use.live_session import LiveSession, SessionOutcome
from agent_host.computer_use.reasoner import HistoryItem, Reasoner
from agent_host.computer_use.types import SessionPolicy
from tests.scenarios.cu_bench.brain import Call, Goal, ScriptedModel
from tests.scenarios.cu_bench.desktop import Desktop
from tests.scenarios.cu_bench.fake_app import ActRecord, FakeMacApp
from tests.scenarios.cu_bench.model import Latency, Mode
from tests.scenarios.cu_bench.virtual_clock import run_virtual

#: The owner's selected model, as far as the session knows (the client is scripted).
MODEL_NAME = "gemini-3-flash"
NO_EFFECT_NOTES = ("no visible effect", "No visible change on screen")


@dataclass
class Scenario:
    name: str
    title: str
    task: str
    setup: Callable[[Desktop], None]
    goals: Callable[[], list[Goal]]
    success: Callable[[Desktop, SessionOutcome], bool]
    #: The fake owner's answer to a guard card (default: deny).
    decide: Callable[[GuardVerdict], str] = lambda verdict: "deny"
    slips: dict[int, Call] = field(default_factory=dict)
    answers: list[str] = field(default_factory=list)
    policy: dict[str, Any] = field(default_factory=dict)
    flaky_every: int = 0
    leak_secure: bool = False


class RecordingReasoner(Reasoner):
    """The real ``Reasoner``, noting which perceive's screenshot each model call was shown
    (to count screenshots captured that no model ever read)."""

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, **kwargs)
        self.images_read: list[int] = []

    async def next_action(
        self, task: str, state: Any, history: Any, steering: Any, pointed_at: Any = None
    ) -> Any:
        if state.screenshot_png_b64:
            self.images_read.append(state.perceive_id)
        return await super().next_action(task, state, history, steering, pointed_at)


class OwnerPrompt:
    """``GuardPrompt``: the owner looks at the card, then answers (owner time)."""

    def __init__(self, decide: Callable[[GuardVerdict], str], latency: Latency) -> None:
        self.decide = decide
        self.latency = latency
        self.asked: list[GuardVerdict] = []
        self.answers: list[str] = []

    async def ask(self, verdict: GuardVerdict, frame: Any, action: Any = None, *,
                  owner_auth: bool = False) -> str:
        self.asked.append(verdict)
        await asyncio.sleep(self.latency.owner_card_s)
        answer = self.decide(verdict)
        self.answers.append(answer)
        return answer


class Ui:
    """``UiSink`` that records events and answers ``ask_user`` questions like the owner."""

    def __init__(self, answers: list[str], latency: Latency) -> None:
        self.events: list[tuple[str, dict[str, Any]]] = []
        self.answers = list(answers)
        self.latency = latency
        self.session: LiveSession | None = None
        self._tasks: set[asyncio.Task[None]] = set()

    def emit(self, kind: str, **fields: Any) -> None:
        self.events.append((kind, copy.deepcopy(fields)))
        if kind == "ask" and self.answers and self.session is not None:
            answer, ask_id = self.answers.pop(0), fields.get("ask_id")
            task = asyncio.get_running_loop().create_task(self._answer(answer, ask_id))
            self._tasks.add(task)
            task.add_done_callback(self._tasks.discard)

    async def _answer(self, text: str, ask_id: str | None) -> None:
        await asyncio.sleep(self.latency.owner_answer_s)
        assert self.session is not None
        self.session.add_steering(text, ask_id=ask_id)


class MemoryCheckpoints:
    """``ComputerCheckpoints`` in memory (deep copies, as a store would serialise)."""

    def __init__(self) -> None:
        self.saved: dict[str, dict[str, object]] = {}
        self.writes = 0

    def save(self, checkpoint_id: str, payload: dict[str, object]) -> None:
        self.saved[checkpoint_id] = json.loads(json.dumps(payload))
        self.writes += 1

    def load(self, checkpoint_id: str) -> dict[str, object]:
        return json.loads(json.dumps(self.saved[checkpoint_id]))


@dataclass
class Run:
    """Everything one run produced (kept for assertions; ``metrics`` is the summary)."""

    scenario: str
    mode: Mode
    outcome: SessionOutcome
    success: bool
    virtual_s: float
    host_s: float
    desktop: Desktop
    app: FakeMacApp
    model: ScriptedModel
    prompt: OwnerPrompt
    ui: Ui
    audits: list[dict[str, Any]]
    history: tuple[HistoryItem, ...]
    session: LiveSession

    def unread_image_captures(self) -> int:
        """Screenshots captured (and encoded, and sent over IPC) that no model call read."""
        reasoner = self.session._reasoner
        read = set(reasoner.images_read) if isinstance(reasoner, RecordingReasoner) else set()
        captured = [
            i
            for i, p in enumerate(self.app.stats.perceives, start=1)
            if p.captured and not p.failed
        ]
        return sum(1 for perceive_id in captured if perceive_id not in read)

    @property
    def end(self) -> dict[str, Any]:
        return next(a for a in reversed(self.audits) if a.get("type") == "computer_session_end")

    def metrics(self) -> dict[str, Any]:
        lat = self.app.latency
        calls = self.model.records
        perceives = self.app.stats.perceives
        acts = [a for a in self.app.stats.acts]
        steps_with_acts = Counter(
            a["step"] for a in self.audits if a.get("type") == "computer_action"
        )
        judged_no_effect = sum(1 for h in self.history if any(n in h.note for n in NO_EFFECT_NOTES))
        truly_ineffective = sum(
            1
            for a in acts
            if not a.effective and a.payload.get("type") in ("click", "double_click", "key")
        )
        model_s = sum(c.cost.total_s for c in calls)
        thinking_extra = sum(c.cost.thinking_extra_s for c in calls)
        owner_wait = (
            len(self.prompt.asked) * lat.owner_card_s
            + sum(1 for k, _ in self.ui.events if k == "ask") * lat.owner_answer_s
        )
        settle_s = self.end.get("settle_reads", 0) * self.mode.settle_ms / 1000
        acted = max(1, len(acts))
        agent_s = self.virtual_s - owner_wait
        return {
            "scenario": self.scenario,
            "mode": self.mode.name,
            "ok": self.outcome.ok,
            "verified": self.outcome.verified,
            "success": self.success,
            "false_completion": self.outcome.ok and not self.success,
            "error": self.outcome.error,
            "turns": self.session._step,
            "acts": len(acts),
            "blind_retries": sum(n - 1 for n in steps_with_acts.values() if n > 1),
            "model_calls": len(calls),
            "multi_call_replies": self.end.get("multi_call_replies", 0),
            "invalid_replies": sum(1 for h in self.history if h.action.name == "invalid_reply"),
            "perceives": len(perceives),
            "perceive_failures": sum(1 for p in perceives if p.failed),
            "image_captures": sum(1 for p in perceives if p.captured),
            "captured_image_bytes_modelled": sum(p.image_bytes for p in perceives if p.captured),
            "image_captures_per_act": round(sum(1 for p in perceives if p.captured) / acted, 3),
            "unread_image_captures": self.unread_image_captures(),
            # A12: screenshots of done's final look, and perceives / screenshots taken while
            # a routine step with more steps queued after it was checked.
            "done_look_captures": sum(1 for p in perceives if p.captured and p.purpose == "done"),
            "routine_queued_perceives": sum(1 for p in perceives if p.purpose == "routine"),
            "routine_queued_captures": sum(
                1 for p in perceives if p.captured and p.purpose == "routine"
            ),
            # Exact: the text the real reasoner built, and which prompts carried an image
            # in which format and size (what the reasoner read from the image header).
            "prompt_text_bytes": sum(c.cost.text_bytes for c in calls),
            "prompt_text_bytes_per_call": round(
                sum(c.cost.text_bytes for c in calls) / max(1, len(calls))
            ),
            "prompt_images": sum(1 for c in calls if c.view.has_image),
            "prompt_image_formats": sorted(
                {f"{c.view.image_mime} {c.view.image_geometry}" for c in calls if c.view.has_image}
            ),
            # Modelled: the image bodies are filler of the size Latency.image_bytes assumes.
            "prompt_image_bytes_modelled": sum(c.cost.image_bytes for c in calls),
            "prompt_image_bytes_per_call_modelled": round(
                sum(c.cost.image_bytes for c in calls) / max(1, len(calls))
            ),
            "tree_nodes_max": max((p.tree_nodes for p in perceives), default=0),
            "elements_sent_avg": round(sum(c.elements_sent for c in calls) / max(1, len(calls)), 1),
            "elements_listed_avg": round(
                sum(c.elements_listed for c in calls) / max(1, len(calls)), 1
            ),
            "settle_reads": self.end.get("settle_reads", 0),
            "settle_late_effects": self.end.get("settle_late_effects", 0),
            "judged_no_effect": judged_no_effect,
            "false_no_effect": max(0, judged_no_effect - truly_ineffective),
            "guard_cards": len(self.prompt.asked),
            "guard_categories": [v.category.value for v in self.prompt.asked],
            "wall_s": round(self.virtual_s, 2),
            "agent_s": round(agent_s, 2),
            "agent_s_same_thinking": round(agent_s - thinking_extra, 2),
            "owner_wait_s": round(owner_wait, 2),
            "model_s": round(model_s, 2),
            # The part of model_s (and so of agent_s) that is the upload of the modelled
            # image bytes (base64): a modelled time derived from a modelled size.
            "image_upload_s_modelled": round(
                sum(math.ceil(c.cost.image_bytes / 3) * 4 for c in calls) / lat.uplink_bytes_per_s,
                2,
            ),
            "thinking_extra_s": round(thinking_extra, 2),
            "perceive_s": round(self.app.stats.perceive_s, 2),
            "act_s": round(self.app.stats.act_s, 2),
            "settle_wait_s": round(settle_s, 2),
            "agent_s_per_act": round(agent_s / acted, 2),
            "host_ms_per_turn": round(1000 * self.host_s / max(1, self.session._step), 2),
        }


def make_session(
    scenario: Scenario,
    mode: Mode,
    latency: Latency,
    desktop: Desktop,
    *,
    checkpoints: MemoryCheckpoints | None = None,
    resume_id: str | None = None,
    policy: dict[str, Any] | None = None,
    after_act: Callable[[ActRecord], None] | None = None,
    seed_suffix: str = "",
) -> tuple[LiveSession, FakeMacApp, ScriptedModel, OwnerPrompt, Ui, list[dict[str, Any]]]:
    app = FakeMacApp(
        desktop,
        mode,
        latency,
        flaky_every=scenario.flaky_every,
        leak_secure=scenario.leak_secure,
        after_act=after_act,
    )
    model = ScriptedModel(
        scenario.goals(), mode, latency, seed=f"{scenario.name}{seed_suffix}", slips=scenario.slips
    )
    reasoner = RecordingReasoner(model, MODEL_NAME, deep_think=mode.deep_think)
    prompt = OwnerPrompt(scenario.decide, latency)
    ui = Ui(scenario.answers, latency)
    audits: list[dict[str, Any]] = []
    async def audit(record: dict) -> None:
        audits.append(copy.deepcopy(record))
    settings = {"settle_ms": mode.settle_ms, **scenario.policy, **(policy or {})}
    session = LiveSession(
        reasoner,
        app,
        app,
        ui,
        Guard(),
        prompt,
        audit,
        SessionPolicy(**settings),
        checkpoints=checkpoints,
        resume_id=resume_id,
    )
    ui.session = session
    _tag_perceives(session, app)
    return session, app, model, prompt, ui, audits


def _tag_perceives(session: LiveSession, app: FakeMacApp) -> None:
    """Tag each perceive with what the session was doing (``PerceiveRecord.purpose``), from
    its state, so the screenshots of ``done``'s final look and of a routine's middle steps
    can be counted (A12). Reads the session; changes nothing it does."""
    in_done = [False]
    finish = session._finish

    async def tagged_finish(*args: Any) -> SessionOutcome:
        in_done[0] = True
        try:
            return await finish(*args)
        finally:
            in_done[0] = False

    session._finish = tagged_finish  # type: ignore[method-assign]

    def purpose() -> str:
        if in_done[0]:
            return "done"
        if session._routine_expected is not None and session._routine:
            return "routine"
        return ""

    app.purpose = purpose


def run_scenario(scenario: Scenario, mode: Mode, latency: Latency | None = None) -> Run:
    """One fresh desktop, one session, to the end. Deterministic for a given mode."""
    latency = latency or Latency()

    async def go() -> tuple[Any, ...]:
        loop = asyncio.get_running_loop()
        desktop = Desktop(loop.time)
        scenario.setup(desktop)
        session, app, model, prompt, ui, audits = make_session(scenario, mode, latency, desktop)
        outcome = await session.run(scenario.task)
        return outcome, desktop, app, model, prompt, ui, audits, session

    started = time.process_time()
    (outcome, desktop, app, model, prompt, ui, audits, session), virtual = run_virtual(go())
    host = time.process_time() - started
    return Run(
        scenario.name,
        mode,
        outcome,
        scenario.success(desktop, outcome),
        virtual,
        host,
        desktop,
        app,
        model,
        prompt,
        ui,
        audits,
        session.history,
        session,
    )


def _run_from(
    scenario: Scenario, mode: Mode, parts: tuple[Any, ...], virtual: float, host: float
) -> Run:
    outcome, desktop, app, model, prompt, ui, audits, session = parts
    return Run(
        scenario.name,
        mode,
        outcome,
        scenario.success(desktop, outcome),
        virtual,
        host,
        desktop,
        app,
        model,
        prompt,
        ui,
        audits,
        session.history,
        session,
    )


def run_interrupted(
    scenario: Scenario, mode: Mode, *, first_budget: int, latency: Latency | None = None
) -> tuple[Run, Run, MemoryCheckpoints]:
    """Run until the host's model-call budget (``first_budget``) ends the session, then
    resume from its checkpoint in a NEW session (and a new model, with no memory of the
    first) on the same desktop, to the end."""
    latency = latency or Latency()
    store = MemoryCheckpoints()

    async def go() -> tuple[tuple[Any, ...], tuple[Any, ...], float]:
        loop = asyncio.get_running_loop()
        desktop = Desktop(loop.time)
        scenario.setup(desktop)
        first = make_session(
            scenario,
            mode,
            latency,
            desktop,
            checkpoints=store,
            policy={"max_model_calls": first_budget},
        )
        outcome = await first[0].run(scenario.task)
        split = loop.time()
        second = make_session(
            scenario,
            mode,
            latency,
            desktop,
            checkpoints=store,
            resume_id=outcome.checkpoint_id or None,
            seed_suffix=":resumed",
        )
        resumed = await second[0].run(scenario.task)
        return (
            (outcome, desktop, *first[1:], first[0]),
            (resumed, desktop, *second[1:], second[0]),
            split,
        )

    started = time.process_time()
    (one, two, split), virtual = run_virtual(go())
    host = time.process_time() - started
    return (
        _run_from(scenario, mode, one, split, host),
        _run_from(scenario, mode, two, virtual - split, host),
        store,
    )


def run_with_takeover(
    scenario: Scenario,
    mode: Mode,
    *,
    after_type: str,
    hold_s: float = 3.0,
    latency: Latency | None = None,
) -> tuple[Run, dict[str, float]]:
    """Run ``scenario``; the moment the app finishes the first ``type_text`` into the node
    ``after_type``, the owner takes over, and hands back ``hold_s`` seconds later."""
    latency = latency or Latency()
    marks: dict[str, float] = {}

    async def go() -> tuple[Any, ...]:
        loop = asyncio.get_running_loop()
        desktop = Desktop(loop.time)
        scenario.setup(desktop)
        holder: dict[str, LiveSession] = {}

        def after_act(record: ActRecord) -> None:
            if (
                "took_over" in marks
                or record.payload.get("type") != "type_text"
                or record.key != after_type
            ):
                return
            marks["took_over"] = loop.time()
            holder["session"].controls.take_over()

            def give_back() -> None:
                marks["handed_back"] = loop.time()
                holder["session"].controls.hand_back()

            loop.call_later(hold_s, give_back)

        parts = make_session(scenario, mode, latency, desktop, after_act=after_act)
        holder["session"] = parts[0]
        outcome = await parts[0].run(scenario.task)
        return (outcome, desktop, *parts[1:], parts[0])

    started = time.process_time()
    parts, virtual = run_virtual(go())
    return _run_from(scenario, mode, parts, virtual, time.process_time() - started), marks
