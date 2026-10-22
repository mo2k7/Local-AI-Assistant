"""Semantic failure tracking unaffected by renumbered element IDs or animations."""

import hashlib
import json
import math
import re
from collections import Counter, deque
from typing import Any

from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.screen_state import ScreenState


class RecoveryTracker:
    def __init__(self, limit: int = 3) -> None:
        self.limit = limit
        self.failures: Counter[str] = Counter()
        self.unknown: set[str] = set()
        self._transitions: deque[tuple[str, str] | None] = deque(maxlen=24)
        self._cycle_blocks: set[tuple[str, str]] = set()

    def record_transition(self, action: PlannedAction, state: ScreenState) -> None:
        # Escape must remain usable to dismiss an open menu while leaving the cycle.
        # Reads/waits never re-enter a mutating transition. They still count toward
        # the governor's finite observation window and host budgets.
        can_block = action.name not in {"read_text", "wait"} and not (
            action.name == "key" and action.args.get("combo") == "escape"
        )
        self._transitions.append(self._cycle_key(action, state) if can_block else None)

    def block_cycle(self, period: int) -> None:
        if not 2 <= period <= 8:
            raise ValueError("Invalid cycle period")
        self._cycle_blocks.update(k for k in list(self._transitions)[-period:] if k is not None)

    def cycle_blocked(self, action: PlannedAction, state: ScreenState) -> bool:
        return self._cycle_key(action, state) in self._cycle_blocks

    def _cycle_key(self, action: PlannedAction, state: ScreenState) -> tuple[str, str]:
        return state.fingerprint(include_ids=False), self.key(action, state)

    @staticmethod
    def key(action: PlannedAction, state: ScreenState) -> str:
        target = state.element(action.args.get("element_id", -1))
        args = {k: v for k, v in action.args.items() if k not in {"element_id", "selector"}}
        identity = (target.role, target.label, target.ancestry) if target else ()
        value = [state.bundle_id, state.window_title, state.url, action.name, identity, args]
        return hashlib.sha256(
            json.dumps(value, sort_keys=True, ensure_ascii=True).encode()
        ).hexdigest()

    def record(
        self, action: PlannedAction, state: ScreenState, *, ok: bool, unknown: bool = False
    ) -> bool:
        key = self.key(action, state)
        if unknown:
            self.unknown.add(key)
        if ok:
            self.failures.pop(key, None)
        else:
            self.failures[key] += 1
        return self.failures[key] >= self.limit

    def blocked(self, action: PlannedAction, state: ScreenState) -> bool:
        key = self.key(action, state)
        return key in self.unknown or self.failures[key] >= self.limit


class DenialMemory:
    """Persist denial identity and point tolerance without labels or raw commands."""

    def __init__(self) -> None:
        self._records: list[dict[str, Any]] = []

    @staticmethod
    def _record(signature: tuple) -> dict[str, Any]:
        def digest(value: object) -> str:
            return hashlib.sha256(json.dumps(value, ensure_ascii=True).encode()).hexdigest()

        targets = signature[3]
        return {
            "key": digest(signature[:3]),
            "target": digest(targets) if all(t[0] != "pt" for t in targets) else "",
            "points": [list(p) for p in signature[4]],
        }

    def add(self, signature: tuple) -> None:
        record = self._record(signature)
        if record not in self._records:
            if len(self._records) >= 10000:
                raise ValueError("Too many denied actions; start a new task")
            self._records.append(record)

    def matches(self, signature: tuple, tolerance: float) -> bool:
        current = self._record(signature)
        for denied in self._records:
            if current["key"] != denied["key"]:
                continue
            if current["target"] and current["target"] == denied["target"]:
                return True
            a, b = current["points"], denied["points"]
            if (
                a
                and len(a) == len(b)
                and all(
                    math.hypot(x[0] - y[0], x[1] - y[1]) <= tolerance
                    for x, y in zip(a, b, strict=True)
                )
            ):
                return True
        return False

    def snapshot(self) -> list[dict[str, Any]]:
        return [{**r, "points": [list(p) for p in r["points"]]} for r in self._records]

    def restore(self, raw: object) -> None:
        if not isinstance(raw, list) or len(raw) > 10000:
            raise ValueError("Invalid denied actions checkpoint")
        for item in raw:
            if (
                not isinstance(item, dict)
                or set(item) != {"key", "target", "points"}
                or not isinstance(item["key"], str)
                or not re.fullmatch(r"[a-f0-9]{64}", item["key"])
                or not isinstance(item["target"], str)
                or (item["target"] and not re.fullmatch(r"[a-f0-9]{64}", item["target"]))
                or not isinstance(item["points"], list)
                or len(item["points"]) > 2
            ):
                raise ValueError("Invalid denied action identity")
            for point in item["points"]:
                if (
                    not isinstance(point, list)
                    or len(point) != 2
                    or any(type(n) not in (int, float) or not math.isfinite(n) for n in point)
                ):
                    raise ValueError("Invalid denied action point")
        self._records = [{**r, "points": [list(p) for p in r["points"]]} for r in raw]
