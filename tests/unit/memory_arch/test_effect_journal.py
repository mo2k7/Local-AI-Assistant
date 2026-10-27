"""The effect journal (spec §11, test matrix §23G "repeated effect attempt", "duplicate
dispatch", "rewind after external effect")."""

from __future__ import annotations

from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import EffectClass, EffectState
from agent_host.core.execution.effects import (
    REPEAT_REFUSAL, EffectJournal, args_digest, effect_class,
)

RUN = "run-" + "a" * 32


@pytest.fixture
def store(tmp_path: Path) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=b"e" * 32)


def journal(store: ArchStore, request_id: str = f"{RUN}.2") -> EffectJournal:
    return EffectJournal(store, request_id=lambda: request_id, intent_revision=lambda _r: 4,
                         clock_ms=lambda: 77)


APPLY = {"action": "apply", "plan_id": "p1", "_request_id": "x", "_tool_call_id": "y"}


@pytest.mark.parametrize("tool, args, expected", [
    ("files", {"action": "read"}, None), ("files", {"action": "find"}, None),
    ("files", {"action": "propose"}, None), ("files", {"action": "apply"}, EffectClass.FILE_WRITE),
    ("files", {"action": "undo"}, EffectClass.FILE_WRITE),
    ("manage_notes", {"action": "create"}, EffectClass.LOCAL_ARTIFACT),
    ("blackboard", {"action": "read"}, None),
    ("blackboard", {"action": "post"}, EffectClass.LOCAL_ARTIFACT),
    ("shell", {"action": "run"}, EffectClass.SHELL), ("shell", {"action": "logs"}, None),
    ("browse_web", {"url": "https://x"}, None), ("computer_use", {}, EffectClass.HOST),
])
def test_effects_are_classified_by_tool_and_action(tool, args, expected):
    assert effect_class(tool, args) is expected


def test_intent_is_recorded_before_and_the_receipt_after(store):
    j = journal(store)
    admission = j.admit("files", APPLY)
    [intent] = store.effects(RUN)
    assert intent.state == EffectState.INTENDED and intent.intent_revision == 4
    assert intent.args_digest == args_digest("files", {"action": "apply", "plan_id": "p1"})
    j.settle(admission, ok=True, result={"ok": True, "output": {"undo_token": "u-1"}})
    [done] = store.effects(RUN)
    assert done.state == EffectState.COMMITTED and done.undo_token_present
    assert done.receipt_ref.startswith("sha256:")


def test_chats_and_reads_record_nothing(store):
    assert journal(store, request_id="chat-request-9").admit("files", APPLY).intent is None
    assert journal(store).admit("files", {"action": "read", "path": "/x"}).intent is None
    assert store.effects(RUN) == []


def test_an_interrupted_effect_is_held_once_then_allowed(store):
    j = journal(store)
    j.admit("files", APPLY)                        # dispatched, then the app closed
    assert j.mark_unknown_after_restart(RUN) == ["files apply"]
    held = j.admit("files", APPLY)                 # the model asks for the same change again
    assert held.intent is None and held.refusal == REPEAT_REFUSAL
    [reconciled] = store.effects(RUN)
    assert reconciled.state == EffectState.RECONCILED
    allowed = j.admit("files", APPLY)              # after checking, it asks once more
    assert allowed.intent is not None and allowed.refusal == ""


def test_a_different_effect_is_not_held_by_an_unknown_one(store):
    j = journal(store)
    j.admit("files", APPLY)
    j.mark_unknown_after_restart(RUN)
    other = j.admit("files", {"action": "apply", "plan_id": "p2"})
    assert other.refusal == "" and other.intent is not None


def test_failed_effects_settle_as_failed_and_committed_ones_are_never_redone(store):
    j = journal(store)
    failed = j.admit("shell", {"action": "run", "command": "make"})
    j.settle(failed, ok=False, result={"ok": False})
    assert store.effects(RUN)[0].state == EffectState.FAILED
    assert j.mark_unknown_after_restart(RUN) == []    # settled effects stay settled


def test_a_broken_store_never_blocks_a_permitted_effect(tmp_path):
    class Broken:
        def effects(self, run_id):
            raise OSError("disk gone")

        def record_effect(self, run_id, intent):
            raise OSError("disk gone")

    j = EffectJournal(Broken(), request_id=lambda: f"{RUN}.1")
    admission = j.admit("files", APPLY)
    assert admission.intent is None and admission.refusal == ""
    j.settle(admission, ok=True, result={})          # no raise
