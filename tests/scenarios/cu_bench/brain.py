"""A scripted, goal-driven model that reads ONLY the prompt it is sent.

It stands in for the owner's selected model behind the real ``Reasoner``: it receives the
exact ``contents`` the reasoner built (task, notebook, history, header, screenshot, element
list, steering), parses them back into a ``View``, and answers with function calls the way
a careful model following the system prompt would:

* it targets elements by the ids in the element list it was shown, and falls back to a
  semantic selector when the element it needs is not listed (rule 12);
* it works through the scenario's goals in order, each with an observable "done" test on
  the view, so it notices when an action had no effect yet;
* after an action whose effect has not shown, it does not repeat it blindly (rule 5): it
  waits (or ``observe``s a known loading condition) once, then retries, at most 3 times;
* in ``multi_call`` mode it sends notebook calls and the action in one reply (A4) and may
  queue typing in a routine (A6); otherwise it sends one call per turn and types each field
  in its own turn, as a model must under the baseline's rules.

Every reply is priced by the latency model and spent on the virtual clock before it
returns, so model time is part of the session's wall time exactly as in reality.
"""

from __future__ import annotations

import asyncio
import json
import random
import re
from collections.abc import Callable
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any

from agent_host.computer_use.actions import NOTEBOOK_ACTIONS
from tests.scenarios.cu_bench.model import CallCost, Latency, Mode, model_call_cost

_ELEMENT = re.compile(
    r'^#(?P<id>\d+) (?P<role>\S+) (?P<label>"(?:[^"\\]|\\.)*")'
    r'(?: = (?P<value>"(?:[^"\\]|\\.)*"))?(?: \[(?P<flags>[^\]]*)\])?'
    r"(?: ancestors=(?P<anc>\[.*\]))?$"
)
_HEADER = re.compile(
    r'^Current screen: app (?P<app>"(?:[^"\\]|\\.)*") \((?P<bundle>"(?:[^"\\]|\\.)*")\), '
    r'window (?P<window>"(?:[^"\\]|\\.)*")(?:, url (?P<url>"(?:[^"\\]|\\.)*"))?$'
)
_GEOMETRY = re.compile(r"^Screenshot is (.+?)\. Give x/y in points\.$", re.MULTILINE)
_CUT = re.compile(r"^\(element list truncated: (\d+) of (\d+) shown")


@dataclass(frozen=True)
class El:
    id: int
    role: str
    label: str
    value: str
    flags: frozenset[str]
    ancestors: tuple[str, ...]


@dataclass(frozen=True)
class HistoryLine:
    text: str
    name: str
    ok: bool | None
    note: str


@dataclass
class View:
    """The prompt, read back: what the model actually saw."""

    app: str = ""
    bundle: str = ""
    window: str = ""
    url: str = ""
    elements: list[El] = field(default_factory=list)
    sent: int = 0  # elements the backend had (from the cut marker, else the listed count)
    has_image: bool = False
    image_mime: str = ""
    #: "<w> x <h> pixels for <W> x <H> points (pixels = points x r)", from the header.
    image_geometry: str = ""
    image_bytes: int = 0
    image_size: tuple[int, int] = (0, 0)
    text_bytes: int = 0
    history: list[HistoryLine] = field(default_factory=list)
    notebook: dict[str, Any] | None = None
    steering: list[str] = field(default_factory=list)
    texts: list[str] = field(default_factory=list)

    def find(
        self,
        role: str | None = None,
        label: str | None = None,
        *,
        value: str | None = None,
        contains: str | None = None,
        where: Callable[[El], bool] | None = None,
    ) -> El | None:
        for el in self.elements:
            if role is not None and el.role != role:
                continue
            if label is not None and el.label != label:
                continue
            if value is not None and el.value != value:
                continue
            if contains is not None and contains not in el.label and contains not in el.value:
                continue
            if where is not None and not where(el):
                continue
            return el
        return None

    def shows(self, text: str) -> bool:
        return (
            any(text in el.label or text in el.value for el in self.elements)
            or text in self.window
            or text in self.url
        )

    @property
    def last(self) -> HistoryLine | None:
        return self.history[-1] if self.history else None


def read_view(contents: list[dict[str, Any]]) -> View:
    view = View()
    parts = contents[0]["parts"]
    for part in parts:
        if "inline_data" in part:
            data = part["inline_data"]["data"]
            view.has_image = True
            view.image_mime = part["inline_data"]["mime_type"]
            view.image_bytes = len(data)
            continue
        text = part.get("text", "")
        view.texts.append(text)
        view.text_bytes += len(text.encode("utf-8"))
        if text.startswith("Task notebook (untrusted data): "):
            view.notebook = json.loads(
                json.loads(text.removeprefix("Task notebook (untrusted data): "))
            )
        elif text.startswith("Steps so far"):
            view.history = [
                _history_line(line) for line in text.splitlines()[1:] if line and line[0].isdigit()
            ]
        elif text.startswith("Current screen: app "):
            m = _HEADER.match(text.splitlines()[0])
            if m:
                view.app, view.bundle, view.window = (
                    json.loads(m[k]) for k in ("app", "bundle", "window")
                )
                view.url = json.loads(m["url"]) if m["url"] else ""
            geometry = _GEOMETRY.search(text)
            view.image_geometry = geometry[1] if geometry else ""
        elif text.startswith("Elements ("):
            for line in text.splitlines()[1:]:
                m = _ELEMENT.match(line)
                if m:
                    view.elements.append(
                        El(
                            int(m["id"]),
                            m["role"],
                            json.loads(m["label"]),
                            json.loads(m["value"]) if m["value"] else "",
                            frozenset((m["flags"] or "").split()),
                            tuple(json.loads(m["anc"])) if m["anc"] else (),
                        )
                    )
                elif (cut := _CUT.match(line)) is not None:
                    view.sent = int(cut[2])
            view.sent = view.sent or len(view.elements)
        elif text.startswith("Persistent owner directions"):
            view.steering = [
                json.loads(line.removeprefix("User said: "))
                for line in text.splitlines()[1:]
                if line.startswith("User said: ")
            ]
    return view


def _history_line(line: str) -> HistoryLine:
    body = line.split(". ", 1)[1] if ". " in line else line
    name = body.split(" ", 1)[0]
    ok: bool | None = None
    note = ""
    for marker, value in ((" -> ok", True), (" -> failed", False)):
        at = body.rfind(marker)
        if at >= 0:
            ok = value
            rest = body[at + len(marker) :]
            if rest.startswith(": "):
                note = _leading_json(rest[2:])
            break
    else:
        if ": " in body:
            note = _leading_json(body.split(": ", 1)[1])
    return HistoryLine(line, name, ok, note)


def _leading_json(text: str) -> str:
    try:
        decoder = json.JSONDecoder()
        value, _ = decoder.raw_decode(text)
        return str(value)
    except ValueError:
        return text


# --- calls and goals ------------------------------------------------------------------------


@dataclass(frozen=True)
class Target:
    """How the model picks an element: by role and label (and optionally value)."""

    role: str
    label: str
    value: str | None = None
    contains: str | None = None

    def find(self, view: View) -> El | None:
        return view.find(self.role, self.label, value=self.value, contains=self.contains)


@dataclass(frozen=True)
class Pick(Target):
    """A target found by a rule over the view (e.g. "the row before this file name");
    ``role`` / ``label`` are what a selector would name when it is not listed."""

    rule: Callable[[View], El | None] | None = None

    def find(self, view: View) -> El | None:
        return self.rule(view) if self.rule is not None else None


def step_done(view: View, step_id: str) -> bool:
    """Whether the notebook in the prompt says plan step ``step_id`` is complete."""
    steps = (view.notebook or {}).get("steps") or []
    return any(s.get("id") == step_id and s.get("done") for s in steps)


def row_of(view: View, role: str, text: str, *, row_role: str = "AXRow") -> El | None:
    """The row element listed just before the element whose value or label is ``text``."""
    previous: El | None = None
    for el in view.elements:
        if el.role == row_role:
            previous = el
        elif el.role == role and text in (el.value, el.label):
            return previous
    return None


@dataclass(frozen=True)
class Call:
    name: str
    args: dict[str, Any]
    target: Target | None = None
    target_key: str = "element_id"


Plan = Callable[[View, "Memory"], list[Call]]
Check = Callable[[View, "Memory"], bool]


@dataclass
class Goal:
    name: str
    done: Check
    calls: Plan
    #: An observable loading condition to ``observe`` (instead of a fixed wait) when the
    #: action's effect has not shown yet.
    expect: dict[str, str] | None = None
    max_tries: int = 3
    #: A note-only goal: done once its calls were sent (and not refused).
    note_only: bool = False
    #: An exploring goal (scroll until something shows): no effect is expected of any one
    #: step, so there is no wait-and-retry; ``max_tries`` bounds the search.
    explore: bool = False


@dataclass
class Memory:
    flags: set[str] = field(default_factory=set)
    attempts: dict[str, int] = field(default_factory=dict)
    waits: dict[str, int] = field(default_factory=dict)
    data: dict[str, Any] = field(default_factory=dict)


def click(role: str, label: str, intent: str, **kw: Any) -> Call:
    return Call("click", {"intent": intent}, Target(role, label, **kw))


def type_into(
    role: str, label: str, text: str, intent: str, *, mode: str = "insert", **kw: Any
) -> Call:
    return Call(
        "type_text", {"intent": intent, "text": text, "mode": mode}, Target(role, label, **kw)
    )


def key(combo: str, intent: str) -> Call:
    return Call("key", {"intent": intent, "combo": combo})


def note(name: str, **args: Any) -> Call:
    return Call(name, args)


def done_call(summary: str, evidence: str) -> Call:
    return Call(
        "done", {"intent": "Report the finished task", "summary": summary, "evidence": evidence}
    )


# --- the model ------------------------------------------------------------------------------


@dataclass
class ModelCallRecord:
    at: float
    cost: CallCost
    elements_listed: int
    elements_sent: int
    calls: list[str]
    view: View


class ScriptedModel:
    """``AgentModelClient`` for the real ``Reasoner``: one scripted reply per call."""

    def __init__(
        self,
        goals: list[Goal],
        mode: Mode,
        latency: Latency,
        *,
        seed: str,
        bundle_window: Callable[[View], tuple[str, str]] | None = None,
        slips: dict[int, Call] | None = None,
    ) -> None:
        self.goals = goals
        self.mode = mode
        self.latency = latency
        self.rng = random.Random(seed)
        self.memory = Memory()
        self.records: list[ModelCallRecord] = []
        self._queue: list[list[Call]] = []  # replies decided, not yet sent
        #: Model-call index -> a deliberately bad reply sent instead (an invalid id, ...).
        self.slips = dict(slips or {})
        self.deep_think_seen: list[bool] = []

    # AgentModelClient
    def supports_computer_agent(self, model: str) -> tuple[bool, str]:
        return True, ""

    async def agent_step_generate(
        self,
        contents: list,
        *,
        tools: list[dict],
        system_instruction: str,
        model: str,
        deep_think: bool = False,
    ) -> Any:
        view = read_view(contents)
        self.deep_think_seen.append(deep_think)
        image_px = (self.mode.image_width, self.mode.image_height) if view.has_image else (0, 0)
        image_bytes = (view.image_bytes // 4) * 3 if view.has_image else 0
        cost = model_call_cost(
            self.latency,
            self.rng,
            text_bytes=view.text_bytes,
            image_bytes=image_bytes,
            image_tokens=self.latency.image_tokens(*image_px) if view.has_image else 0,
            deep_think=deep_think,
        )
        index = len(self.records)
        calls = [self.slips.pop(index)] if index in self.slips else self.decide(view)
        rendered = [self._render(call, view) for call in calls]
        self.records.append(
            ModelCallRecord(
                asyncio.get_running_loop().time(),
                cost,
                len(view.elements),
                view.sent,
                [c["name"] for c in rendered],
                view,
            )
        )
        await asyncio.sleep(cost.total_s)
        parts = [
            SimpleNamespace(
                text=None, function_call=SimpleNamespace(name=c["name"], args=c["args"])
            )
            for c in rendered
        ]
        return SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=parts))])

    # -- decisions ---------------------------------------------------------------------

    def decide(self, view: View) -> list[Call]:
        m = self.memory
        if self._queue:
            return self._queue.pop(0)
        for goal in self.goals:
            if goal.name in m.flags:
                continue
            if goal.done(view, m):
                m.flags.add(goal.name)
                continue
            tries = m.attempts.get(goal.name, 0)
            if tries and not (goal.note_only or goal.explore) and m.waits.get(goal.name, 0) < tries:
                # Its effect has not shown: look again before trying anything else.
                m.waits[goal.name] = m.waits.get(goal.name, 0) + 1
                if goal.expect is not None:
                    return [
                        Call(
                            "observe",
                            {
                                "intent": f"Wait for: {goal.name}",
                                "expect": dict(goal.expect),
                                "timeout_ms": 3000,
                            },
                        )
                    ]
                return [Call("wait", {"intent": f"Give the app a moment: {goal.name}", "ms": 1000})]
            if tries >= goal.max_tries:
                return [done_call(f"Could not {goal.name}", "unverifiable")]
            m.attempts[goal.name] = tries + 1
            calls = goal.calls(view, m)
            if goal.note_only:
                m.flags.add(goal.name)
            return self._shape(goal, calls)
        raise AssertionError("the scripted model ran out of goals without calling done")

    def _shape(self, goal: Goal, calls: list[Call]) -> list[Call]:
        """Fit one goal's calls to the mode's replies.

        With multi-call replies (A4) a reply carries the notebook calls and ONE real action
        (a later real call would be ignored, never queued); without them, one call per
        reply. A routine that types expands into one ``type_text`` per field when typing
        cannot be queued (pre-A6). Whatever does not fit now is sent in the next turns.
        """
        expanded: list[Call] = []
        for call in calls:
            if (
                call.name == "sequence"
                and not self.mode.routine_typing
                and any(s.name == "type_text" for s in call.args["steps"])
            ):
                # Each field in its own turn (pre-A6): the routine's expectations go with it.
                expanded.extend(
                    Call(
                        s.name,
                        {k: v for k, v in s.args.items() if k != "_expect"},
                        s.target,
                        s.target_key,
                    )
                    for s in call.args["steps"]
                )
            else:
                expanded.append(call)
        replies: list[list[Call]] = []
        current: list[Call] = []
        for call in expanded:
            real = call.name not in NOTEBOOK_ACTIONS
            if current and (
                not self.mode.multi_call or any(c.name not in NOTEBOOK_ACTIONS for c in current)
            ):
                replies.append(current)
                current = []
            current.append(call)
            if real and not self.mode.multi_call:
                replies.append(current)
                current = []
        if current:
            replies.append(current)
        first, *rest = replies
        self._queue = rest
        return first

    def _render(self, call: Call, view: View) -> dict[str, Any]:
        """Resolve a target to an element id from THIS view, or a selector when unlisted."""
        args = dict(call.args)
        if call.name == "sequence":
            steps = []
            for step in args["steps"]:
                rendered = self._render(step, view)
                step_args = {
                    k: v for k, v in rendered["args"].items() if k not in ("intent", "element_id")
                }
                if step.target is not None:
                    step_args["selector"] = self._selector(step.target, view)
                expect = step_args.pop("_expect", None) or {"bundle": view.bundle}
                steps.append({"action": rendered["name"], "args": step_args, "expect": expect})
            args["steps"] = steps
            return {"name": "sequence", "args": args}
        if call.target is not None:
            el = call.target.find(view)
            if el is not None:
                args[call.target_key] = el.id
            else:
                args.pop(call.target_key, None)
                args["selector"] = self._selector(call.target, view)
        return {"name": call.name, "args": args}

    @staticmethod
    def _selector(target: Target, view: View) -> dict[str, Any]:
        return {
            "bundle": view.bundle,
            "window": view.window,
            "role": target.role,
            "label": target.label,
        }
