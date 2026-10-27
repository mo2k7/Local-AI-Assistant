"""A run report in Markdown (the app renders the same text to PDF).

Owner-facing text from the run (task, steps, paths) is escaped so it can't add headings,
tables or links. The answer keeps its own Markdown, but raw HTML is neutralised (``<`` →
``&lt;``). All costs are estimates from the model price table, so they show as "≈".
"""

from __future__ import annotations

import re
import time
from dataclasses import dataclass
from typing import Any, Final

from agent_host.contracts.types.mission import BestOfGroup, BestOfState, BestOfVariant
from agent_host.contracts.types.runs import RunSnapshot, RunState
from agent_host.core.mission.facts import RunFacts

MAX_TITLE_CHARS: Final = 80
MAX_AGENT_EXCERPT_CHARS: Final = 2_000
BUDGET_STOP_REASON: Final = "Stopped at the budget"   # the run manager's reason
_INLINE_SPECIAL: Final = re.compile(r"([\\`*_\[\]#|<>])")
_FILENAME_UNSAFE: Final = re.compile(r"[^A-Za-z0-9 ._-]+")


@dataclass(frozen=True)
class RunReportDoc:
    title: str
    filename: str
    markdown: str

    def to_wire(self) -> dict[str, Any]:
        return {"title": self.title, "filename": self.filename, "markdown": self.markdown}


def md_inline(text: str) -> str:
    """One line of untrusted text, safe inside a heading, list item or table cell."""
    flat = " ".join(text.replace("\r", "\n").split("\n"))
    return _INLINE_SPECIAL.sub(r"\\\1", flat)


def report_title(task: str) -> str:
    first = next((line.strip() for line in task.splitlines() if line.strip()), "")
    return first[:MAX_TITLE_CHARS]


def report_filename(title: str, kind: str = "Run report") -> str:
    safe = " ".join(_FILENAME_UNSAFE.sub(" ", title).split())
    base = f"{kind} - {safe}" if safe else kind
    return base[:MAX_TITLE_CHARS].rstrip(" .-") + ".md"


@dataclass(frozen=True)
class HelperResult:
    """One agent a lead started (lead + workers), for the lead's report."""

    task: str
    state: RunState
    cost_usd: float
    answer: str
    cut_short: bool = False

    @classmethod
    def of(cls, snap: RunSnapshot, facts: RunFacts | None) -> HelperResult:
        return cls(task=snap.spec.task, state=snap.state, cost_usd=snap.cost_usd,
                   answer="" if facts is None else facts.answer,
                   cut_short=snap.state is RunState.STOPPED and snap.reason == BUDGET_STOP_REASON)


def _state(state: RunState) -> str:
    return state.value.replace("_", " ").capitalize()


def _agents(helpers: tuple[HelperResult, ...]) -> list[str]:
    """Each agent's task, state and cost, then an excerpt of its answer as quoted plain text."""
    lines = ["", "## Agents", "", "| Agent | State | Cost |", "|---|---|---|"]
    for helper in helpers:
        state = _state(helper.state) + (", cut short by its budget" if helper.cut_short else "")
        lines.append(f"| {md_inline(report_title(helper.task))} | {state} | "
                     f"≈ ${helper.cost_usd:.4f} |")
    for number, helper in enumerate(helpers, 1):
        lines += ["", f"### {number}. {md_inline(report_title(helper.task))}", ""]
        answer = helper.answer.strip()
        if not answer:
            lines.append("_No answer yet._")
            continue
        excerpt = answer[:MAX_AGENT_EXCERPT_CHARS]
        lines += [f"> {md_inline(line)}" if line.strip() else ">" for line in excerpt.splitlines()]
        if len(answer) > MAX_AGENT_EXCERPT_CHARS:
            lines += ["> …", "", "_Shortened. The agent's own report has its whole answer._"]
    return lines


def _when(ms: int) -> str:
    return time.strftime("%Y-%m-%d %H:%M", time.localtime(ms / 1000))


def _duration(snap: RunSnapshot) -> str:
    if snap.ended_ms is None:
        return "—"
    seconds = max(0, (snap.ended_ms - snap.started_ms) // 1000)
    if seconds < 60:
        return f"{seconds} s"
    if seconds < 3600:
        return f"{seconds // 60} min {seconds % 60} s"
    return f"{seconds // 3600} h {seconds % 3600 // 60} min"


def render_report(snap: RunSnapshot, facts: RunFacts | None, *,
                  paths: tuple[str, ...] | None, now_ms: int,
                  helpers: tuple[HelperResult, ...] | None = None) -> RunReportDoc:
    title = report_title(snap.spec.task)
    approvals = "0" if facts is None else f"{facts.approvals} ({facts.approvals_denied} denied)"
    rows = [
        ("State", snap.state.value.replace("_", " ").capitalize()),
        ("Started", _when(snap.started_ms)),
        ("Duration", _duration(snap)),
        ("Model", snap.spec.model or "Default"),
        ("Tokens", f"{snap.tokens:,}"),
        ("Cost", f"≈ ${snap.cost_usd:.4f}"),
        ("Files changed", str(snap.files_touched)),
        ("Approvals", approvals),
    ]
    lines = [f"# {md_inline(title) or 'Run report'}", "", "| | |", "|---|---|"]
    lines += [f"| {name} | {md_inline(value)} |" for name, value in rows]
    if facts is not None and facts.steps:
        lines += ["", "## Steps", ""]
        lines += [f"{i}. {md_inline(step)}" for i, step in enumerate(facts.steps, 1)]
    if paths is not None:
        lines += ["", "## Files changed", ""]
        lines += [f"- {md_inline(path)}" for path in paths] or ["_No files changed._"]
    if helpers:
        lines += _agents(helpers)
    lines += ["", "## Result", ""]
    answer = "" if facts is None else facts.answer.strip()
    lines.append(answer.replace("<", "&lt;") if answer else "_No answer yet._")
    if facts is not None and facts.answer_truncated:
        lines += ["", "_The answer was cut to 64,000 characters._"]
    lines += ["", "---", "", f"_Exported from AI Agent on {_when(now_ms)}._", ""]
    return RunReportDoc(title=title, filename=report_filename(title), markdown="\n".join(lines))


def _footer(now_ms: int) -> list[str]:
    return ["", "---", "", f"_Exported from AI Agent on {_when(now_ms)}._", ""]


def render_group_report(
        group: BestOfGroup,
        sides: tuple[tuple[BestOfVariant, RunSnapshot | None, RunFacts | None], ...], *,
        now_ms: int) -> RunReportDoc:
    """One report for a best-of-N group: every variant's state, tokens, cost and answer, and
    which one the owner chose."""
    title = report_title(group.task)
    chosen = next((v.label for v in group.variants if v.run_id == group.chosen_run_id), None)
    status = chosen or ("Cancelled" if group.state is BestOfState.CANCELLED
                        else "Not chosen yet")
    total = sum(snap.cost_usd for _, snap, _ in sides if snap is not None)

    def name(variant: BestOfVariant) -> str:
        return variant.label + (" (chosen)" if variant.run_id == group.chosen_run_id else "")

    lines = [f"# {md_inline(title) or 'Best-of-N report'}", "", "| | |", "|---|---|",
             f"| Variants | {len(group.variants)} |", f"| Chosen | {md_inline(status)} |",
             f"| Total cost | ≈ ${total:.4f} |", "",
             "| Variant | State | Tokens | Cost | Duration |", "|---|---|---|---|---|"]
    for variant, snap, _ in sides:
        if snap is None:
            lines.append(f"| {name(variant)} | No longer kept | — | — | — |")
        else:
            lines.append(f"| {name(variant)} | {_state(snap.state)} | {snap.tokens:,} | "
                         f"≈ ${snap.cost_usd:.4f} | {_duration(snap)} |")
    for variant, snap, facts in sides:
        lines += ["", f"## {name(variant)}", ""]
        if snap is None:
            lines.append("_This variant's run is no longer kept._")
            continue
        answer = "" if facts is None else facts.answer.strip()
        lines.append(answer.replace("<", "&lt;") if answer else "_No answer yet._")
    lines += _footer(now_ms)
    return RunReportDoc(title=title, filename=report_filename(title, "Best-of-N report"),
                        markdown="\n".join(lines))
