"""Independent flags for each optimization (Session 7, spec §25; ADR-0007).

Stored encrypted in ``arch.db``, changed only from the app (UI-only ``arch.flags_set``). The
launch environment can force any flag off (``AI_AGENT_ARCH_DISABLE=name,name``) for recovery.
A failure inside an optimization trips its breaker for this process: the optimization turns
off, the reason is kept, and work falls back to the same model and effort; it never retries in
a loop. Turning an optimization off never changes a permission.

A flag whose optimization has no code path yet is ``available=False``: it reads off, says so,
and can't be turned on, so no switch claims work that isn't happening (honest labels).
"""

from __future__ import annotations

import logging
import os
import threading
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import DocStorePort

logger = logging.getLogger(__name__)
DOC: Final = "arch-flags"


@dataclass(frozen=True)
class FlagSpec:
    name: str
    default: bool
    label: str
    why: str
    available: bool = True


FLAGS: Final[tuple[FlagSpec, ...]] = (
    FlagSpec("structured_context", True, "Organized context",
             "Keeps your words whole and puts stable parts first so repeats cost less."),
    # Gemini's own implicit caching needs no switch (stable prefixes come from
    # structured_context; Settings › Privacy says what Google caches). This flag is for explicit
    # cached contents, which aren't built.
    FlagSpec("provider_caching", False, "Reuse repeated prompt parts",
             "This optimization isn't built yet. Gemini already bills repeated leading text at "
             "its cached rate on its own.", available=False),
    FlagSpec("adaptive_compaction", True, "Archive finished results in long tasks",
             "Old, finished tool results are stored exactly and can be read back."),
    FlagSpec("semantic_reuse", False, "Reuse earlier decisions on unchanged data",
             "Off until it has been measured on real tasks. When on, only when the data, "
             "instructions and model are exactly the same."),
    FlagSpec("procedures", True, "Saved procedures for recurring tasks",
             "Exact steps reused; judgment calls made fresh each time."),
    FlagSpec("incremental_recompute", True, "Redo only what changed",
             "Unchanged steps of a plan are reused; changed inputs are recomputed."),
    FlagSpec("prefix_scheduling", False, "Send similar requests together",
             "This optimization isn't built yet. When it is, it never delays a request you are "
             "waiting on.", available=False),
    FlagSpec("discourse_state", True, "Remember where the chat stands",
             "Keeps track of what was already explained and how you like answers, so follow-ups "
             "skip repeated setup."),
    FlagSpec("artifact_capture", True, "Keep big tables exact",
             "Large tables you read are kept as tables instead of being retyped."),
    FlagSpec("durable_runs", True, "Agents survive a restart",
             "An agent's progress is saved so it can go on after the app reopens."),
)
_BY_NAME: Final = {spec.name: spec for spec in FLAGS}


class ArchFlags:
    def __init__(self, docs: DocStorePort | None, *,
                 env: Mapping[str, str] | None = None) -> None:
        self._docs = docs
        raw = (env if env is not None else os.environ).get("AI_AGENT_ARCH_DISABLE", "")
        self._forced_off = frozenset(p.strip() for p in raw.split(",") if p.strip())
        self._lock = threading.Lock()
        self._tripped: dict[str, str] = {}
        self._values: dict[str, bool] = {}
        if docs is not None:
            try:
                stored = docs.get_doc(DOC) or {}
                self._values = {k: bool(v) for k, v in stored.items() if k in _BY_NAME
                                and isinstance(v, bool)}
            except Exception as exc:
                logger.warning("optimization flags unreadable; defaults used: %s",
                               type(exc).__name__)

    def enabled(self, name: str) -> bool:
        spec = _BY_NAME.get(name)
        if spec is None:
            raise KeyError(name)
        if not spec.available:
            return False
        with self._lock:
            if name in self._forced_off or name in self._tripped:
                return False
            return self._values.get(name, spec.default)

    def set(self, name: str, value: bool) -> None:
        if name not in _BY_NAME:
            raise ValueError(f"unknown optimization {name!r}")
        if value and not _BY_NAME[name].available:
            raise ValueError(f"{_BY_NAME[name].label}: this optimization isn't built yet")
        with self._lock:
            self._values[name] = bool(value)
            if value:
                self._tripped.pop(name, None)      # the owner turned it back on
            snapshot = dict(self._values)
        if self._docs is not None:
            self._docs.put_doc(DOC, snapshot)

    def trip(self, name: str, reason: str) -> None:
        with self._lock:
            if name in _BY_NAME and name not in self._tripped:
                self._tripped[name] = reason[:200]
                logger.warning("optimization %s turned off for this session: %s", name, reason)

    def snapshot(self) -> list[dict[str, Any]]:
        out = []
        for spec in FLAGS:
            with self._lock:
                forced = spec.name in self._forced_off
                tripped = self._tripped.get(spec.name, "")
                value = self._values.get(spec.name, spec.default) and spec.available
            out.append({"name": spec.name, "label": spec.label, "why": spec.why,
                        "enabled": value and not forced and not tripped, "default": spec.default,
                        "set": value, "available": spec.available, "forced_off": forced,
                        "stopped_reason": tripped})
        return out
