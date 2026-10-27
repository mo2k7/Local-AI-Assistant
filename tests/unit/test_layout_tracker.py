"""Session 3: one run's layout, with hysteresis, pin, undo and the owner's pick."""

from agent_host.contracts.types.workspace_layout import (
    LayoutIntent, LayoutReason, RunLayout, layout_for,
)
from agent_host.core.workspace.tracker import LayoutTracker

RID = "run-" + "d" * 32
CODE, RESEARCH, DOC = LayoutIntent.CODE, LayoutIntent.RESEARCH, LayoutIntent.DOCUMENT


def tracker(intent: LayoutIntent = LayoutIntent.CHAT) -> LayoutTracker:
    initial: RunLayout = layout_for(RID, intent, reason=LayoutReason.DEFAULT, pinned=False,
                                    layout_seq=1, can_undo=False)
    return LayoutTracker(RID, initial)


def test_layout_intent_stable_across_steps():
    t = tracker()
    assert t.observe(CODE) is None                  # 1st signal: no switch
    assert t.observe(None) is None                  # silence keeps the streak
    switched = t.observe(CODE)
    assert switched is not None and switched.intent is CODE
    assert switched.reason is LayoutReason.CLASSIFIED and switched.layout_seq == 2
    assert t.observe(RESEARCH) is None              # one stray call
    assert t.observe(CODE) is None                  # streak broken; still code
    assert t.current.intent is CODE


def test_signal_for_the_current_intent_resets_a_pending_switch():
    t = tracker(CODE)
    assert t.observe(RESEARCH) is None
    assert t.observe(CODE) is None
    assert t.observe(RESEARCH) is None
    assert t.current.intent is CODE


def test_pin_freezes_layout():
    t = tracker()
    pinned = t.pin()
    assert pinned.pinned and pinned.reason is LayoutReason.PINNED and pinned.layout_seq == 2
    for _ in range(5):
        assert t.observe(CODE) is None
    unpinned = t.unpin()
    assert not unpinned.pinned and unpinned.intent is LayoutIntent.CHAT
    assert t.observe(CODE) is None and t.observe(CODE).intent is CODE


def test_undo_restores_previous_and_pins():
    t = tracker()
    t.observe(DOC)
    t.observe(DOC)
    assert t.current.can_undo
    undone = t.undo()
    assert undone is not None and undone.intent is LayoutIntent.CHAT
    assert undone.pinned and undone.reason is LayoutReason.UNDONE
    assert t.observe(DOC) is None and t.observe(DOC) is None   # pinned after undo


def test_undo_with_no_history_returns_none():
    assert tracker().undo() is None


def test_undo_twice_walks_back_one_step_each_time():
    t = tracker()
    t.choose(CODE)
    t.choose(DOC)
    assert t.undo().intent is CODE
    assert t.undo().intent is LayoutIntent.CHAT
    assert t.undo() is None
    assert not t.current.can_undo


def test_choose_pins_owner_intent():
    t = tracker()
    chosen = t.choose(RESEARCH)
    assert chosen.intent is RESEARCH and chosen.pinned and chosen.reason is LayoutReason.OWNER
    assert chosen.can_undo


def test_layout_seq_increments_on_every_change():
    t = tracker()
    seqs = [t.pin().layout_seq, t.unpin().layout_seq, t.choose(CODE).layout_seq,
            t.undo().layout_seq]
    assert seqs == [2, 3, 4, 5]


def test_pinning_twice_changes_nothing():
    t = tracker()
    first = t.pin()
    assert t.pin() == first
