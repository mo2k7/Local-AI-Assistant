"""Task-aware workspace layouts (power features Session 3). Stdlib only.

The backend classifies each run (code, research, documents, data, computer use, chat) and
names a layout from a fixed table of native panels. The app draws the panels; the engine
sends data, never code or HTML. Panel ids are stable per run and kind, so the app can key
matched-geometry transitions on them while the layout changes around them.

Wire: ``docs/mission-protocol.md`` (notification ``run.layout``).
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum
from types import MappingProxyType
from typing import Any, Final

from agent_host.contracts.types.runs import is_run_id


class LayoutIntent(StrEnum):
    CODE = "code"
    RESEARCH = "research"
    DOCUMENT = "document"
    DATA = "data"
    COMPUTER = "computer"
    CHAT = "chat"


class PanelKind(StrEnum):
    """The allowlist of native panels. Nothing else can be shown."""

    TIMELINE = "timeline"
    TERMINAL = "terminal"
    DIFF = "diff"
    SOURCES = "sources"
    DOCUMENT = "document"
    NOTES = "notes"
    TABLE = "table"
    CHART = "chart"
    CHECKLIST = "checklist"
    SCREEN = "screen"


class PanelRole(StrEnum):
    PRIMARY = "primary"
    SIDE = "side"


class LayoutReason(StrEnum):
    CLASSIFIED = "classified"   # the task rules or the run's tools decided
    HINT = "hint"               # a cheap model hint decided (rules were inconclusive)
    REMEMBERED = "remembered"   # the workspace's last layout
    PINNED = "pinned"           # the owner pinned the current layout
    OWNER = "owner"             # the owner picked this layout
    UNDONE = "undone"           # the owner undid the last change
    DEFAULT = "default"         # nothing to go on: chat


_P, _S = PanelRole.PRIMARY, PanelRole.SIDE
LAYOUT_PANELS: Final[Mapping[LayoutIntent, tuple[tuple[PanelKind, PanelRole], ...]]] = (
    MappingProxyType({
        LayoutIntent.CHAT: ((PanelKind.TIMELINE, _P),),
        LayoutIntent.CODE: ((PanelKind.TIMELINE, _P), (PanelKind.TERMINAL, _S),
                            (PanelKind.DIFF, _S)),
        LayoutIntent.RESEARCH: ((PanelKind.TIMELINE, _P), (PanelKind.SOURCES, _S),
                                (PanelKind.NOTES, _S)),
        LayoutIntent.DOCUMENT: ((PanelKind.DOCUMENT, _P), (PanelKind.TIMELINE, _S)),
        LayoutIntent.DATA: ((PanelKind.TABLE, _P), (PanelKind.CHART, _S),
                            (PanelKind.TIMELINE, _S)),
        LayoutIntent.COMPUTER: ((PanelKind.SCREEN, _P), (PanelKind.CHECKLIST, _S),
                                (PanelKind.TIMELINE, _S)),
    })
)


def panel_id(run_id: str, kind: PanelKind) -> str:
    """The panel's id: the same for this run and kind in every layout."""
    return f"{run_id}.{kind.value}"


@dataclass(frozen=True)
class PanelSpec:
    id: str
    kind: PanelKind
    role: PanelRole

    def to_wire(self) -> dict[str, Any]:
        return {"id": self.id, "kind": self.kind.value, "role": self.role.value}


@dataclass(frozen=True)
class RunLayout:
    """The layout one run shows now. ``layout_seq`` counts this run's layout changes."""

    run_id: str
    intent: LayoutIntent
    panels: tuple[PanelSpec, ...]
    reason: LayoutReason
    pinned: bool
    layout_seq: int
    can_undo: bool

    def __post_init__(self) -> None:
        if not is_run_id(self.run_id):
            raise ValueError("run_id must be a run id")
        if isinstance(self.layout_seq, bool) or not isinstance(self.layout_seq, int) \
                or self.layout_seq < 1:
            raise ValueError("layout_seq must be an int >= 1")

    def to_wire(self) -> dict[str, Any]:
        return {"run_id": self.run_id, "intent": self.intent.value,
                "panels": [panel.to_wire() for panel in self.panels],
                "reason": self.reason.value, "pinned": self.pinned,
                "layout_seq": self.layout_seq, "can_undo": self.can_undo}


def layout_for(run_id: str, intent: LayoutIntent, *, reason: LayoutReason, pinned: bool,
               layout_seq: int, can_undo: bool) -> RunLayout:
    panels = tuple(PanelSpec(panel_id(run_id, kind), kind, role)
                   for kind, role in LAYOUT_PANELS[intent])
    return RunLayout(run_id, intent, panels, reason, pinned, layout_seq, can_undo)


__all__ = [
    "LAYOUT_PANELS", "LayoutIntent", "LayoutReason", "PanelKind", "PanelRole", "PanelSpec",
    "RunLayout", "layout_for", "panel_id",
]
