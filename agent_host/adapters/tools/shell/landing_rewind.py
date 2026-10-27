"""Rewind (Session 1, runs protocol §2.7): a run's VM landings since a checkpoint, as steps of
the owner's rewind. Found by the run's prompt ids (``LandingUndo.tokens_for``) and reversed
through ``LandingUndo.reverse``, which checks every step first (all or nothing) and never
deletes. What it refuses stays as it is and is reported with its reason, never forced.
"""

from __future__ import annotations

import os
from collections.abc import Iterable
from functools import partial

from agent_host.adapters.tools.shell.lander import LandingRecord, LandingUndo
from agent_host.contracts.ports.file_undo import ExternalUndo, PlanUndoOutcome

# `reverse` refusals (ValueError text) → the rewind's reasons, first match wins.
_REFUSALS = (
    ("unknown landing undo token", "already_undone"), ("read only", "read_only"),
    ("always-blocked", "blocked"), ("protected", "blocked"), ("not a granted", "outside_roots"),
    ("its folder is gone or is now a link", "outside_roots"),  # the granted root itself
    ("exists again", "occupied"), ("changed after it landed", "changed"), ("is gone", "changed"),
)


def landing_undos(undo: LandingUndo | None, *, request_ids: Iterable[str],
                  since_ms: int) -> list[ExternalUndo]:
    """The run's landings at or after ``since_ms``, newest first (none before the shell is
    set up, or after a backend restart: the records are in memory)."""
    if undo is None:
        return []
    steps = []
    for token in undo.tokens_for(set(request_ids), since_ms):
        record = undo.get(token)
        if record is None or not record.steps:
            continue
        steps.append(ExternalUndo(at_ms=int(record.at * 1000), name=_name(record),
                                  undo=partial(_reverse, undo, token)))
    return steps


def _name(record: LandingRecord) -> str:
    names = list(dict.fromkeys(os.path.basename(step.path) for step in record.steps))
    return names[0] if len(names) == 1 else f"{names[0]} and {len(names) - 1} more"


def _reverse(undo: LandingUndo, token: str) -> tuple[PlanUndoOutcome, str | None]:
    try:
        undo.reverse(token)
    except PermissionError:
        return "failed", "permission"
    except ValueError as refused:
        text = str(refused).lower()
        return "cant_undo", next((why for marker, why in _REFUSALS if marker in text), "changed")
    except OSError:
        return "failed", "io"
    return "undone", None
