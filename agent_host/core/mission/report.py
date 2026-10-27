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

from agent_host.contracts.types.runs import RunSnapshot
from agent_host.core.mission.facts import RunFacts

MAX_TITLE_CHARS: Final = 80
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


def report_filename(title: str) -> str:
    safe = " ".join(_FILENAME_UNSAFE.sub(" ", title).split())
    base = f"Run report - {safe}" if safe else "Run report"
    return base[:MAX_TITLE_CHARS].rstrip(" .-") + ".md"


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
                  paths: tuple[str, ...] | None, now_ms: int) -> RunReportDoc:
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
    lines += ["", "## Result", ""]
    answer = "" if facts is None else facts.answer.strip()
    lines.append(answer.replace("<", "&lt;") if answer else "_No answer yet._")
    if facts is not None and facts.answer_truncated:
        lines += ["", "_The answer was cut to 64,000 characters._"]
    lines += ["", "---", "", f"_Exported from AI Agent on {_when(now_ms)}._", ""]
    return RunReportDoc(title=title, filename=report_filename(title), markdown="\n".join(lines))
