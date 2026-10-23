"""The Mac app, simulated: ``perceive`` and ``act`` over a ``Desktop``, at modelled speed.

It implements the session's ``ScreenSource`` and ``Actuator`` ports the way the real app
and the IPC adapters do together: the payload is built by the app's walk (``ax.walk``) and
parsed by the backend's real ``screen_state_from_payload``; ``want_image=False`` skips the
capture and the adapter marks the state ``image_omitted``; an act names the perceive it was
checked against, and the app refuses it when that perceive is no longer its latest, or when
the id no longer resolves to the expected role and label.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from dataclasses import dataclass, field, fields, replace
from typing import Any

from agent_host.computer_use.ports import ActResult, PerceptionError, screen_state_from_payload
from agent_host.computer_use.screen_state import ScreenState, parse_element
from tests.scenarios.cu_bench.ax import (
    Listed,
    Node,
    count_nodes,
    element_dict,
    fake_image,
    to_wire,
    walk,
)
from tests.scenarios.cu_bench.desktop import Act, Desktop, Outcome
from tests.scenarios.cu_bench.model import Latency, Mode

SCREEN_CHANGED = "screen changed since this action was planned"


def _state_class(limit: int, prioritize: bool) -> type[ScreenState]:
    """A ``ScreenState`` whose model text uses ``limit`` / ``prioritize`` (the baseline's
    400 in tree order). Everything else (guard, pre-check, fingerprint) is unchanged."""

    class _Listed(ScreenState):
        def to_model_text(
            self, limit_: int = limit, *, prioritize: bool = prioritize, keep_ids: Any = ()
        ) -> str:
            return ScreenState.to_model_text(self, limit_, prioritize=prioritize, keep_ids=keep_ids)

    _Listed.__name__ = f"ScreenState_{limit}_{'prio' if prioritize else 'tree'}"
    return _Listed


@dataclass
class PerceiveRecord:
    at: float
    want_image: bool
    captured: bool
    image_bytes: int
    sent: int
    tree_nodes: int
    truncated: bool
    failed: bool = False
    #: What the session was doing when it perceived (``FakeMacApp.purpose``): "done" for
    #: ``done``'s final look, "routine" while a routine step with more queued is checked.
    purpose: str = ""


@dataclass
class ActRecord:
    at: float
    payload: dict[str, Any]
    key: str
    ok: bool
    effective: bool
    error: str = ""


@dataclass
class AppStats:
    perceives: list[PerceiveRecord] = field(default_factory=list)
    acts: list[ActRecord] = field(default_factory=list)
    perceive_s: float = 0.0
    act_s: float = 0.0


class FakeMacApp:
    """``ScreenSource`` + ``Actuator`` for one session."""

    def __init__(
        self,
        desktop: Desktop,
        mode: Mode,
        latency: Latency,
        *,
        flaky_every: int = 0,
        leak_secure: bool = False,
        after_act: Callable[[ActRecord], None] | None = None,
    ) -> None:
        self.desktop = desktop
        self.mode = mode
        self.latency = latency
        self.flaky_every = flaky_every
        self.leak_secure = leak_secure
        self.after_act = after_act
        self.stats = AppStats()
        self._perceive_id = 0
        self._ids: dict[int, list[str]] = {}
        self._state_class = (
            ScreenState
            if (mode.list_limit, mode.prioritize) == (200, True)
            else _state_class(mode.list_limit, mode.prioritize)
        )
        self.wire_payloads: list[dict[str, Any]] = []  # every payload sent (for leak checks)
        #: Set by the runner: what the session is doing right now (tags each perceive).
        self.purpose: Callable[[], str] = lambda: ""

    # -- perceive --------------------------------------------------------------------------

    async def perceive(self, *, want_image: bool = True) -> ScreenState:
        lat = self.latency
        loop = asyncio.get_running_loop()
        started = loop.time()
        purpose = self.purpose()
        capture = want_image or self.mode.capture_always
        total = lat.perceive_image_s if capture else lat.perceive_text_s
        await asyncio.sleep(lat.ax_snapshot_at_s)
        self.desktop.settle()
        world = self.desktop.front_world
        window, menu_bar = world.build(), world.menu_bar()
        result = walk(window, menu_bar)
        self._perceive_id += 1
        perceive_id = self._perceive_id
        image_b64, image_len = "", 0
        if capture:
            image_len = lat.image_bytes(self.mode, world.complexity)
            image_b64 = fake_image(
                self.mode.image_mime, self.mode.image_width, self.mode.image_height, image_len
            )
        payload, keys = to_wire(
            result,
            perceive_id=perceive_id,
            app_name=world.app_name,
            bundle_id=world.bundle_id,
            window_title=world.window_title(),
            url=world.url(),
            screenshot_b64=image_b64,
            screenshot_mime=self.mode.image_mime,
            leak_secure=self.leak_secure,
        )
        await asyncio.sleep(max(0.0, total - lat.ax_snapshot_at_s))
        self.stats.perceive_s += loop.time() - started
        failed = (
            bool(self.flaky_every)
            and len(self.stats.perceives) % self.flaky_every == self.flaky_every - 1
        )
        self.stats.perceives.append(
            PerceiveRecord(
                started,
                want_image,
                capture,
                image_len,
                len(payload["elements"]),
                count_nodes(window) + count_nodes(menu_bar),
                result.truncated,
                failed,
                purpose,
            )
        )
        if failed:
            raise PerceptionError("AX tree unavailable (the app did not answer in time)")
        self._ids[perceive_id] = keys
        self.wire_payloads.append({k: v for k, v in payload.items() if k != "screenshot_png_b64"})
        state = screen_state_from_payload(payload)
        if self._state_class is not ScreenState:
            state = self._state_class(**{f.name: getattr(state, f.name) for f in fields(state)})
        # The IPC adapter's rule: set from what the backend asked for, never from the reply.
        return state if want_image else replace(state, image_omitted=True)

    # -- act -------------------------------------------------------------------------------

    def _find(self, root: Node, key: str) -> tuple[Node, tuple[str, ...]] | None:
        stack: list[tuple[Node, tuple[str, ...]]] = [(root, ())]
        while stack:
            node, ancestry = stack.pop()
            if node.key == key:
                return node, ancestry
            stack.extend((child, (*ancestry, node.role)) for child in reversed(node.children))
        return None

    def _focused_key(self, root: Node) -> str:
        best: Node | None = None
        for node in root.iter():
            if node.focused and (
                best is None or node.frame[2] * node.frame[3] < best.frame[2] * best.frame[3]
            ):
                best = node
        return best.key if best is not None else ""

    async def act(self, payload: dict, *, perceive_id: int | None = None) -> ActResult:
        lat = self.latency
        loop = asyncio.get_running_loop()
        started = loop.time()
        kind = str(payload.get("type"))
        typing = (
            len(str(payload.get("text", ""))) * lat.type_s_per_char if kind == "type_text" else 0.0
        )
        wait = int(payload.get("ms", 0)) / 1000 if kind == "wait" else 0.0
        await asyncio.sleep(lat.act_s / 2)
        self.desktop.settle()
        result, record = self._apply(kind, payload, perceive_id)
        await asyncio.sleep(lat.act_s / 2 + typing + wait)
        if result.ok and record is not None:
            result = replace(result, after=self._after(record.key, payload))
        self.stats.act_s += loop.time() - started
        if record is not None:
            self.stats.acts.append(record)
            if self.after_act is not None:
                self.after_act(record)
        return result

    def _apply(
        self, kind: str, payload: dict, perceive_id: int | None
    ) -> tuple[ActResult, ActRecord | None]:
        now = asyncio.get_running_loop().time()
        if perceive_id is not None and perceive_id != self._perceive_id:
            return ActResult(False, SCREEN_CHANGED, "ax", {"found": True}, None), ActRecord(
                now, dict(payload), "", False, False, SCREEN_CHANGED
            )
        world = self.desktop.front_world
        root = world.build()
        node: Node | None = None
        key = ""
        if "element_id" in payload:
            keys = self._ids.get(perceive_id or self._perceive_id, [])
            index = int(payload["element_id"]) - 1
            key = keys[index] if 0 <= index < len(keys) else ""
            found = self._find(root, key) if key else None
            if found is None or (found[0].role, found[0].label) != (
                payload.get("expect_role", found[0].role),
                payload.get("expect_label", found[0].label),
            ):
                return ActResult(
                    False, "target not found", "ax", {"found": False}, None
                ), ActRecord(now, dict(payload), key, False, False, "target not found")
            node = found[0]
        elif kind in ("key", "type_text"):
            key = self._focused_key(root)
            found = self._find(root, key) if key else None
            node = found[0] if found else None
        if kind == "open_app":
            ok = self.desktop.activate(str(payload.get("name", "")))
            outcome = Outcome(ok=ok, error="" if ok else "no such app")
        elif kind == "wait":
            outcome = Outcome(effective=False)
        else:
            outcome = world.act(Act(kind, node, dict(payload)))
        result = ActResult(
            outcome.ok,
            outcome.error,
            "ax",
            {"found": True},
            None,
            typed_chars=outcome.typed_chars if not outcome.ok else None,
            document=outcome.document,
        )
        return result, ActRecord(
            now, dict(payload), key, outcome.ok, outcome.ok and outcome.effective, outcome.error
        )

    def _after(self, key: str, payload: dict) -> Any:
        """The acted-on element re-read right after the act (``act_result.after``)."""
        if not key:
            return None
        world = self.desktop.front_world
        root = world.build()
        found = self._find(root, key)
        if found is None:
            return None
        element_id = int(payload.get("element_id", 0)) or 1
        return parse_element(
            element_dict(Listed(found[0], found[1]), element_id, leak_secure=self.leak_secure)
        )
