"""The simulated desktop: apps (worlds), which one is in front, and effects that land late.

A world owns its app's state and builds its full AX tree from it on demand. An act changes
the state at once, or schedules the change for later on the (virtual) clock: a sheet that
animates in, a page that loads, a tab that selects a beat after the click. A perceive
reads the state as it is at the moment the app reads the AX tree.
"""

from __future__ import annotations

import hashlib
import heapq
import itertools
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Any

from agent_host.computer_use.document_actions import DocumentRead
from tests.scenarios.cu_bench.ax import SCREEN_H, SCREEN_W, Node

MENU_BAR_H = 25.0
WINDOW: tuple[float, float, float, float] = (
    0.0,
    MENU_BAR_H,
    float(SCREEN_W),
    SCREEN_H - MENU_BAR_H,
)


@dataclass
class Act:
    """One act the app received, resolved to the world's node (``None`` when untargeted)."""

    type: str
    node: Node | None
    payload: dict[str, Any]


@dataclass
class Outcome:
    ok: bool = True
    error: str = ""
    typed_chars: int | None = None
    document: DocumentRead | None = None
    #: Ground truth: did the act change anything (now or later)?
    effective: bool = True


@dataclass
class EffectRecord:
    at: float
    label: str


@dataclass(order=True)
class _Timer:
    due: float
    seq: int
    fn: Callable[[], None] = field(compare=False)
    label: str = field(compare=False)


class World:
    """One app. Subclasses build the tree and handle acts."""

    app_name = ""
    bundle_id = ""
    #: Visual complexity of the window, scaling the modelled screenshot size.
    complexity = 1.0

    def __init__(self) -> None:
        self.desktop: Desktop | None = None
        self.log: list[str] = []  # what changed, in order (ground truth for assertions)

    # -- for subclasses ------------------------------------------------------------------

    def window_title(self) -> str:
        raise NotImplementedError

    def url(self) -> str:
        return ""

    def build(self) -> Node:
        """The window's full AX tree (role AXWindow)."""
        raise NotImplementedError

    def menu_titles(self) -> tuple[str, ...]:
        return ("File", "Edit", "View", "Window", "Help")

    def act(self, act: Act) -> Outcome:
        return Outcome(ok=False, error=f"{act.type} is not supported here", effective=False)

    # -- helpers -------------------------------------------------------------------------

    def later(self, delay: float, fn: Callable[[], None], label: str) -> None:
        assert self.desktop is not None
        self.desktop.later(delay, fn, f"{self.app_name}: {label}")

    def note(self, what: str) -> None:
        self.log.append(what)

    def menu_bar(self) -> Node:
        bar = Node("menubar", "AXMenuBar", "", frame=(0.0, 0.0, float(SCREEN_W), MENU_BAR_H))
        x = 10.0
        for title in ("Apple", self.app_name, *self.menu_titles()):
            width = 14.0 + 8.0 * len(title)
            bar.add(f"menubar:{title}", "AXMenuBarItem", title, frame=(x, 0.0, width, MENU_BAR_H))
            x += width
        return bar


def window_node(world: World, *, title: str | None = None) -> Node:
    """An AXWindow with the usual three title-bar buttons."""
    win = Node(
        "window",
        "AXWindow",
        title if title is not None else world.window_title(),
        frame=WINDOW,
        actions=("AXRaise",),
    )
    x, y, *_ = WINDOW
    for i, name in enumerate(("close button", "minimize button", "zoom button")):
        win.add(
            f"window:{name}",
            "AXButton",
            name,
            frame=(x + 8 + 20 * i, y + 6, 14.0, 14.0),
            subrole={0: "AXCloseButton", 1: "AXMinimizeButton", 2: "AXZoomButton"}[i],
        )
    return win


def revision_of(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def utf16_len(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


class Desktop:
    def __init__(self, clock: Callable[[], float]) -> None:
        self._clock = clock
        self.worlds: dict[str, World] = {}
        self.front = ""
        self._timers: list[_Timer] = []
        self._seq = itertools.count()
        self.effects: list[EffectRecord] = []

    def add(self, world: World, *, front: bool = False) -> World:
        world.desktop = self
        self.worlds[world.bundle_id] = world
        if front or not self.front:
            self.front = world.bundle_id
        return world

    @property
    def front_world(self) -> World:
        return self.worlds[self.front]

    def now(self) -> float:
        return self._clock()

    def later(self, delay: float, fn: Callable[[], None], label: str) -> None:
        heapq.heappush(self._timers, _Timer(self.now() + delay, next(self._seq), fn, label))

    def settle(self) -> None:
        """Apply every late effect that is due by now."""
        now = self.now()
        while self._timers and self._timers[0].due <= now + 1e-9:
            timer = heapq.heappop(self._timers)
            timer.fn()
            self.effects.append(EffectRecord(timer.due, timer.label))

    def pending_effects(self) -> int:
        return len(self._timers)

    def activate(self, name: str, delay: float = 0.15) -> bool:
        """``open_app``: bring the app called ``name`` to the front (after ``delay``)."""
        for bundle, world in self.worlds.items():
            if world.app_name.casefold() == name.casefold():

                def bring() -> None:
                    self.front = bundle

                self.later(delay, bring, f"activate {world.app_name}")
                return True
        return False
