"""Per-request tool declarations (Session 7; owner, 2026-10-27: "it takes ages calling tools").

Every model call carried all 16 tools' declarations (~7.4K tokens) and their routing text. A
request now gets a core set plus the groups it calls for: its own words, a tool the owner names,
or a group this chat already used. The choice is made once per request and kept for every step
of its tool chain, in a fixed order, so the chain repeats the same prefix (Gemini's implicit
cache); a captured table adds ``artifact`` and owner steering can add the tools the new direction needs. Selection never grants anything: it only narrows what the model is offered,
after the mode's own filter, and every call still meets the tool's checks and cards.
"""

from __future__ import annotations

import re
import threading
from collections import OrderedDict
from collections.abc import Mapping, Sequence
from typing import Any, Final

CORE_TOOLS: Final = ("browse_web", "files", "grant_folder_access", "request_permission",
                     "search_past_chats", "shell")
_I = re.IGNORECASE
TEAM_MAIL: Final = ("send_message", "read_messages", "wait_for_message")
GROUPS: Final[dict[str, tuple[tuple[str, ...], re.Pattern[str]]]] = {
    "agents": (("agent_status", "collect", "delegate", "stop_agent", *TEAM_MAIL), re.compile(
        r"\b(agents?|helpers?|sub-?agents?|in parallel|parallel|delegate|at the same time|"
        r"teammates?|team|research|compare|several (?:sites|products|sources|options)|each of)\b", _I)),
    "screen": (("computer_use", "read_screen"), re.compile(
        r"\b(screen|on[- ]screen|click|tap|window|menu|button|dock|desktop|scroll|"
        r"open (?:safari|mail|finder|notes|messages|music|photos|settings|the app|an app|app)|"
        r"type (?:into|in)|this (?:page|site|tab|window)|what's on|use my (?:computer|mac)|"
        r"control my|operate)\b", _I)),
    "notes": (("manage_notes",), re.compile(
        r"\b(notes?|notepad|note pad|session pad|flash ?cards?|quiz(?:zes)?|study|tags?|"
        r"write (?:it|this|that) down|jot|save (?:it|this|that) (?:to|in)|export)\b", _I)),
    "tables": (("artifact",), re.compile(
        # Data words only: "answers as tables" is about format, not data (the owner's own
        # trivial prompt said so).
        r"\b(csv|tsv|xlsx?|spreadsheets?|worksheets?|totals?|sums?|sum up|averages?|"
        r"group by|pivot|per (?:region|month|category|day|year|customer|person|product))\b",
        _I)),
}
# Keep any new mode-eligible declaration available until it has a routing rule.
CONDITIONAL_TOOLS: Final = {"skill", "blackboard"}.union(
    *(names for names, _ in GROUPS.values()))
MAX_CHATS: Final = 500


def _name(tool: Mapping[str, Any]) -> str:
    return str(tool.get("name", "")).strip()


class ToolSelector:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._chat_groups: OrderedDict[str, set[str]] = OrderedDict()

    def _groups_of(self, tool_name: str) -> list[str]:
        return [group for group, (names, _words) in GROUPS.items() if tool_name in names]

    def note_used(self, session_id: str, tool_name: str) -> None:
        """A tool this chat called: its group stays offered for the chat's follow-ups."""
        groups = self._groups_of(tool_name)
        if not session_id or not groups:
            return
        with self._lock:
            self._chat_groups.setdefault(session_id, set()).update(groups)
            self._chat_groups.move_to_end(session_id)
            while len(self._chat_groups) > MAX_CHATS:
                self._chat_groups.popitem(last=False)

    def select(self, tools: Sequence[Mapping[str, Any]], *, prompt: str, session_id: str,
               has_skills: bool = False, in_run: bool = False,
               keep: Sequence[Mapping[str, Any]] = ()) -> list[Any]:
        """``tools`` is what the mode already allows; the result is a subset, in name order."""
        offered = {_name(tool) for tool in tools}
        wanted = offered - CONDITIONAL_TOOLS
        wanted.update(_name(tool) for tool in keep)
        with self._lock:
            used = set(self._chat_groups.get(session_id, ()))
        for group, (names, words) in GROUPS.items():
            if group in used or words.search(prompt):
                wanted.update(names)
        lowered = prompt.lower()
        wanted.update(name for name in offered if name and name.lower() in lowered)
        if has_skills:
            wanted.add("skill")
        if in_run:
            wanted.update(("blackboard", *TEAM_MAIL))
        chosen = [tool for tool in tools if _name(tool) in wanted]
        if not chosen:                    # nothing matched (an unusual tool set): offer all
            chosen = list(tools)
        return sorted(chosen, key=_name)

    def after_result(self, chosen: list[Any], tools: Sequence[Mapping[str, Any]], *, tool: str,
                     result: Any) -> list[Any]:
        """A step's result can bring a tool in for the rest of the request: a table captured
        from a read names ``artifact``. Unchanged: the same list object (same prefix)."""
        if tool != "files" or "artifact" in {_name(t) for t in chosen}:
            return chosen
        output = result.get("output") if isinstance(result, Mapping) else None
        if not (isinstance(output, Mapping) and isinstance(output.get("as_table"), Mapping)
                and output["as_table"].get("artifact")):
            return chosen
        extra = [t for t in tools if _name(t) == "artifact"]
        return sorted([*chosen, *extra], key=_name) if extra else chosen

    def after_history(self, chosen: list[Any], tools: Sequence[Mapping[str, Any]],
                      history: Sequence[Any]) -> list[Any]:
        """At a step boundary: a ``files`` result in this request that captured a table brings
        in ``artifact`` (unchanged otherwise: the same list object, the same prefix)."""
        if "artifact" in {_name(t) for t in chosen}:
            return chosen
        for content in history:
            for part in getattr(content, "parts", None) or []:
                response = getattr(part, "function_response", None)
                if response is not None and getattr(response, "name", "") == "files":
                    grown = self.after_result(chosen, tools, tool="files", result=response.response)
                    if grown is not chosen:
                        return grown
        return chosen
