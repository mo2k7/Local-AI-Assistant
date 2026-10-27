"""Session 3: layout intents, the fixed panel allowlist and stable panel ids."""

from dataclasses import FrozenInstanceError

import pytest

from agent_host.contracts.types.workspace_layout import (
    LAYOUT_PANELS, LayoutIntent, LayoutReason, PanelKind, PanelRole, PanelSpec, RunLayout,
    layout_for, panel_id,
)

RID = "run-" + "a" * 32


def _layout(intent: LayoutIntent, seq: int = 1) -> RunLayout:
    return layout_for(RID, intent, reason=LayoutReason.CLASSIFIED, pinned=False,
                      layout_seq=seq, can_undo=seq > 1)


def test_every_layout_uses_only_allowlisted_panels_and_has_timeline():
    assert set(LAYOUT_PANELS) == set(LayoutIntent)
    for intent, panels in LAYOUT_PANELS.items():
        kinds = [kind for kind, _ in panels]
        assert PanelKind.TIMELINE in kinds, intent
        assert sum(role is PanelRole.PRIMARY for _, role in panels) == 1, intent
        assert len(set(kinds)) == len(kinds), intent
        assert all(isinstance(kind, PanelKind) for kind in kinds)


def test_layout_table_is_exactly_the_planned_one():
    table = {intent.value: [(k.value, r.value) for k, r in panels]
             for intent, panels in LAYOUT_PANELS.items()}
    assert table == {
        "chat": [("timeline", "primary")],
        "code": [("timeline", "primary"), ("terminal", "side"), ("diff", "side")],
        "research": [("timeline", "primary"), ("sources", "side"), ("notes", "side")],
        "document": [("document", "primary"), ("timeline", "side")],
        "data": [("table", "primary"), ("chart", "side"), ("timeline", "side")],
        "computer": [("screen", "primary"), ("checklist", "side"), ("timeline", "side")],
    }


def test_layout_table_is_read_only():
    with pytest.raises(TypeError):
        LAYOUT_PANELS[LayoutIntent.CHAT] = ()  # type: ignore[index]


def test_panel_ids_stable_per_run_and_kind_across_layouts():
    code, doc = _layout(LayoutIntent.CODE, 1), _layout(LayoutIntent.DOCUMENT, 2)
    code_ids = {p.kind: p.id for p in code.panels}
    doc_ids = {p.kind: p.id for p in doc.panels}
    assert code_ids[PanelKind.TIMELINE] == doc_ids[PanelKind.TIMELINE] == f"{RID}.timeline"
    assert panel_id(RID, PanelKind.DIFF) == f"{RID}.diff"


def test_run_layout_wire_is_ids_and_enums_only():
    wire = _layout(LayoutIntent.CODE, 3).to_wire()
    assert set(wire) == {"run_id", "intent", "panels", "reason", "pinned", "layout_seq",
                         "can_undo"}
    assert wire["intent"] == "code" and wire["reason"] == "classified"
    assert wire["layout_seq"] == 3 and wire["can_undo"] is True and wire["pinned"] is False
    assert wire["panels"][0] == {"id": f"{RID}.timeline", "kind": "timeline",
                                 "role": "primary"}


def test_layout_for_rejects_bad_run_id_and_seq():
    with pytest.raises(ValueError):
        layout_for("not-a-run", LayoutIntent.CHAT, reason=LayoutReason.DEFAULT, pinned=False,
                   layout_seq=1, can_undo=False)
    with pytest.raises(ValueError):
        layout_for(RID, LayoutIntent.CHAT, reason=LayoutReason.DEFAULT, pinned=False,
                   layout_seq=0, can_undo=False)


def test_panel_spec_is_frozen():
    spec = PanelSpec(id=f"{RID}.timeline", kind=PanelKind.TIMELINE, role=PanelRole.PRIMARY)
    with pytest.raises(FrozenInstanceError):
        spec.role = PanelRole.SIDE  # type: ignore[misc]
