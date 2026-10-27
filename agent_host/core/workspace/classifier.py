"""Rules that name a run's layout intent from its task text and the tools it uses.

Each rule adds a weighted vote for one intent. ``classify`` decides only on a clear winner
(a total of at least 2, ahead of the runner-up by at least 1); otherwise it returns None and
the caller keeps the current layout, or asks the cheap model hint at the start of a run.
Tool summaries are host-built text ("Ran git diff --stat", "Read sales.csv").
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from types import MappingProxyType
from typing import Final

from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.workspace_layout import LayoutIntent

CODE, RESEARCH, DOCUMENT, DATA, COMPUTER = (
    LayoutIntent.CODE, LayoutIntent.RESEARCH, LayoutIntent.DOCUMENT, LayoutIntent.DATA,
    LayoutIntent.COMPUTER,
)
DECIDE_AT: Final = 2
MARGIN: Final = 1


@dataclass(frozen=True)
class Signal:
    intent: LayoutIntent
    weight: int


_TOOL_INTENTS: Final[Mapping[str, Signal]] = MappingProxyType({
    "computer_use": Signal(COMPUTER, 3),
    "read_screen": Signal(COMPUTER, 3),
    "browse_web": Signal(RESEARCH, 2),
    "read_document": Signal(DOCUMENT, 2),
    "notes": Signal(RESEARCH, 1),
    "manage_notes": Signal(RESEARCH, 1),
})
_FILE_TOOLS: Final = frozenset({"files", "read_file"})
_SHELL_CODE: Final = re.compile(
    r"\b(git|diff|patch|pytest|swift|cargo|npm|pnpm|make|xcodebuild|tsc|go|mvn|gradle)\b")
_SHELL_DATA: Final = re.compile(r"\b(pandas|duckdb|sqlite3|csvkit|jq)\b")
# Installs in the agent's environment (Session 5 runs them as VM installs): code work.
_SHELL_INSTALL: Final = re.compile(
    r"^\s*(apk|apt|apt-get|brew|gem|cargo|pip3?|npm|pnpm|yarn)\b.*\b(add|install)\b")
# Session 5's `mac` bridge: opening apps or the screen is computer use, anything else code.
_MAC: Final = re.compile(r"^\s*mac\s+(\S+)")
_MAC_COMPUTER: Final = frozenset({"open", "screencapture", "osascript"})
_EXTENSION: Final = re.compile(r"\.([A-Za-z0-9]{1,8})\b")


def _extensions(intent: LayoutIntent, weight: int, names: str) -> dict[str, Signal]:
    return {ext: Signal(intent, weight) for ext in names.split()}


_EXTENSIONS: Final[Mapping[str, Signal]] = MappingProxyType({
    **_extensions(CODE, 2, "py swift js ts tsx jsx go rs java kt c cc cpp h m rb php sh toml "
                           "yaml yml"),
    **_extensions(DOCUMENT, 2, "pdf docx doc pages rtf epub key pptx"),
    **_extensions(DOCUMENT, 1, "md txt"),
    **_extensions(DATA, 2, "csv tsv xlsx xls numbers parquet sqlite db json"),
})


def _words(*phrases: str) -> re.Pattern[str]:
    return re.compile(r"\b(" + "|".join(re.escape(p) for p in phrases) + r")\b", re.IGNORECASE)


_TASK_WORDS: Final[tuple[tuple[LayoutIntent, re.Pattern[str]], ...]] = (
    (CODE, _words("bug", "fix", "refactor", "compile", "build", "test", "function", "repo",
                  "commit", "code")),
    (RESEARCH, _words("research", "compare", "find", "look up", "sources", "latest", "news")),
    (DOCUMENT, _words("pdf", "document", "report", "essay", "contract", "summarise",
                      "summarize")),
    (DATA, _words("csv", "spreadsheet", "chart", "plot", "table", "dataset", "average")),
    (COMPUTER, _words("click", "open the app", "fill in", "fill out", "on screen", "safari",
                      "finder")),
)


def signals_from_tool(name: str, summary: str) -> tuple[Signal, ...]:
    if name in _TOOL_INTENTS:
        return (_TOOL_INTENTS[name],)
    if name == "shell":
        if mac := _MAC.match(summary):
            return (Signal(COMPUTER if mac.group(1) in _MAC_COMPUTER else CODE, 2),)
        if _SHELL_INSTALL.search(summary):
            return (Signal(CODE, 2),)
        if _SHELL_DATA.search(summary):
            return (Signal(DATA, 2),)
        return (Signal(CODE, 2 if _SHELL_CODE.search(summary) else 1),)
    if name in _FILE_TOOLS:
        return tuple(_EXTENSIONS[ext.lower()] for ext in _EXTENSION.findall(summary)
                     if ext.lower() in _EXTENSIONS)
    return ()


def signals_from_task(task: str, mode: ExecutionMode,
                      skill_mode: str = "assistant") -> tuple[Signal, ...]:
    signals = [Signal(intent, 1) for intent, words in _TASK_WORDS
               for _ in words.finditer(task)]
    if mode is ExecutionMode.TEACHER:
        signals.append(Signal(RESEARCH, 1))
    if skill_mode == "code":               # Session 2's skill mode pill
        signals.append(Signal(CODE, 1))
    elif skill_mode == "research":
        signals.append(Signal(RESEARCH, 1))
    return tuple(signals)


def classify(signals: Iterable[Signal]) -> LayoutIntent | None:
    totals: dict[LayoutIntent, int] = {}
    for signal in signals:
        totals[signal.intent] = totals.get(signal.intent, 0) + signal.weight
    ranked = sorted(totals.values(), reverse=True)
    if not ranked or ranked[0] < DECIDE_AT:
        return None
    if len(ranked) > 1 and ranked[0] - ranked[1] < MARGIN:
        return None
    return max(totals, key=lambda intent: totals[intent])


def intent_of_tool(name: str, summary: str) -> LayoutIntent | None:
    """One tool call's vote, when it is strong enough on its own."""
    return classify(signals_from_tool(name, summary))
