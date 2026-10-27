"""The effect journal: intent before dispatch, receipt after, reconcile before repeating
(Session 7, spec §11 "external effects"; ADR-0010).

Every changing tool call an agent run makes through the one tool executor is recorded as an
``EffectIntent`` before it runs (arguments only as a digest) and settled with a receipt digest
after. After a crash an intent without a receipt is ``INDETERMINATE``. If the run then asks for
the exact same effect again, the first repeat is refused once with an explanation, so the model
checks what actually happened first; the next identical call runs normally. Authorization is
not decided here: the executor and the tools still check it at run time, every time.
"""

from __future__ import annotations

import json
import logging
import secrets
import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass, replace
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import TaskCheckpointStorePort
from agent_host.contracts.types.memory_arch import (
    EffectClass, EffectIntent, EffectState, canonical_digest,
)
from agent_host.contracts.types.runs import run_id_of

logger = logging.getLogger(__name__)

_FILE_CHANGES: Final = frozenset({"create_folder", "rename", "copy", "apply", "undo"})
_NOTE_CHANGES: Final = frozenset({"create", "update", "delete", "reorder"})
_SHELL_RUNS: Final = frozenset({"run", "run_many", "stop"})
_PRIVATE_KEYS: Final = frozenset({"_request_id", "_tool_call_id"})

REPEAT_REFUSAL: Final = (
    "This exact step was started earlier, but the app closed before its result was recorded, "
    "so it may already have happened. Check the current state first (for example read the "
    "file, list the folder or look at the notes). If it still needs doing, ask for it again.")


def effect_class(tool: str, arguments: Mapping[str, Any]) -> EffectClass | None:
    """What a call can change outside the conversation, or None for a read."""
    action = str(arguments.get("action", ""))
    if tool == "files":
        return EffectClass.FILE_WRITE if action in _FILE_CHANGES else None
    if tool == "manage_notes":
        return EffectClass.LOCAL_ARTIFACT if action in _NOTE_CHANGES else None
    if tool == "blackboard":
        return EffectClass.LOCAL_ARTIFACT if action == "post" else None
    if tool == "shell":
        return EffectClass.SHELL if action in _SHELL_RUNS or not action else None
    if tool == "computer_use":
        return EffectClass.HOST
    return None


def args_digest(tool: str, arguments: Mapping[str, Any]) -> str:
    clean = {k: v for k, v in arguments.items() if k not in _PRIVATE_KEYS}
    try:
        return canonical_digest([tool, json.loads(json.dumps(clean, default=str))])
    except (TypeError, ValueError):
        return canonical_digest([tool, repr(sorted(clean.items()))])


@dataclass(frozen=True)
class Admission:
    intent: EffectIntent | None   # None: not an effect, or not an agent run
    refusal: str = ""             # set when this repeat must be reconciled first
    run_id: str = ""


class EffectJournal:
    def __init__(self, store: TaskCheckpointStorePort, *,
                 request_id: Callable[[], str],
                 intent_revision: Callable[[str], int] = lambda _run_id: 0,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        self._store, self._request_id, self._revision = store, request_id, intent_revision
        self._clock = clock_ms

    def admit(self, tool: str, arguments: Mapping[str, Any]) -> Admission:
        kind = effect_class(tool, arguments)
        run_id = run_id_of(self._request_id())
        if kind is None or run_id is None:
            return Admission(None)
        digest = args_digest(tool, arguments)
        action = str(arguments.get("action", ""))
        try:
            for prior in self._store.effects(run_id):
                if (prior.state == EffectState.INDETERMINATE and prior.tool == tool
                        and prior.action == action and prior.args_digest == digest):
                    self._store.record_effect(run_id, replace(
                        prior, state=EffectState.RECONCILED,
                        note="a repeat was held so the outcome could be checked"))
                    return Admission(None, refusal=REPEAT_REFUSAL, run_id=run_id)
            intent = EffectIntent(effect_id=f"fx-{secrets.token_hex(8)}", tool=tool,
                                  action=action, args_digest=digest,
                                  state=EffectState.INTENDED,
                                  intent_revision=self._revision(run_id),
                                  created_ms=self._clock(), note=kind.value)
            self._store.record_effect(run_id, intent)
        except Exception as exc:   # the journal must never block a permitted effect
            logger.warning("effect intent not recorded: %s", type(exc).__name__)
            return Admission(None, run_id=run_id)
        return Admission(intent, run_id=run_id)

    def settle(self, admission: Admission, *, ok: bool, result: Any) -> None:
        if admission.intent is None:
            return
        undo = isinstance(result, Mapping) and _has_undo_token(result)
        try:
            receipt = canonical_digest(json.loads(json.dumps(result, default=str)))
        except (TypeError, ValueError):
            receipt = canonical_digest(repr(result))
        try:
            self._store.record_effect(admission.run_id, replace(
                admission.intent, state=EffectState.COMMITTED if ok else EffectState.FAILED,
                receipt_ref=receipt, undo_token_present=undo))
        except Exception as exc:
            logger.warning("effect receipt not recorded: %s", type(exc).__name__)

    def mark_unknown_after_restart(self, run_id: str) -> list[str]:
        """At restore: intents that never got a receipt are INDETERMINATE. Returns what they
        were ("files rename"), for the note the resumed run is given."""
        unknown: list[str] = []
        for intent in self._store.effects(run_id):
            if intent.state in (EffectState.INTENDED, EffectState.DISPATCHED):
                self._store.record_effect(run_id, replace(intent,
                                                          state=EffectState.INDETERMINATE))
                unknown.append(f"{intent.tool} {intent.action}".strip())
        return unknown


def _has_undo_token(value: Any, depth: int = 0) -> bool:
    if depth > 6:
        return False
    if isinstance(value, Mapping):
        token = value.get("undo_token")
        if isinstance(token, str) and token:
            return True
        return any(_has_undo_token(v, depth + 1) for v in value.values())
    if isinstance(value, (list, tuple)):
        return any(_has_undo_token(v, depth + 1) for v in value)
    return False
