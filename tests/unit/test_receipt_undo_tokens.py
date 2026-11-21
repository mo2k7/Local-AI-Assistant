"""Direct tokens and receipt undo observe the same file change."""
from pathlib import Path

import pytest

from agent_host.contracts.ports.access import bind_workspace, reset_workspace
from tests.unit.test_files_plan_undo import files, home  # noqa: F401
from tests.unit.test_files_recording import task  # noqa: F401


def test_token_marks_origin_and_records_the_reversal_in_the_acting_task(files, home: Path, task):  # noqa: F811
    from agent_host.contracts.types.task_context import bind_task, reset_task

    journal, origin = task
    path = home / "inbox/Expenses"
    changes = files[0].changes
    token = changes.direct({"action": "create_folder", "path": str(path)})["undo_token"]
    later = journal.begin(request_id="later", session_id="s-1", client=None, prompt="Undo",
                          mode="direct", deep_think=False)
    binding = bind_task(later)
    try:
        assert changes.reverse(token)["ok"]
    finally:
        reset_task(binding)
    original, = journal._live[origin].record.ops
    reversal, = journal._live[later.task_id].record.ops
    assert original.status == "undone" and original.undone_by == "model"
    assert original.trashed_to == reversal.destination and not path.exists()
    assert reversal.cause == "model_undo" and reversal.undo.action == "put_back"
    assert reversal.undo.original == str(path) and Path(reversal.undo.path).is_dir()
    assert changes.undo_engine.undo(reversal.undo, now_ms=reversal.at_ms, task_id=later.task_id,
                                    op_id=reversal.op_id).outcome == "undone"
    assert path.is_dir()
    with pytest.raises(ValueError, match="expired"):
        changes.reverse(token)


def test_owner_reversal_invalidates_its_direct_token(files, home: Path, task):  # noqa: F811
    journal, task_id = task
    changes = files[0].changes
    original, renamed = home / "inbox/before", home / "inbox/after"
    original.write_text("report")
    token = changes.direct({"action": "rename", "path": str(original),
                            "new_name": renamed.name})["undo_token"]
    entry, = journal._live[task_id].record.ops
    assert changes.undo_engine.undo(entry.undo, now_ms=entry.at_ms, task_id=task_id,
                                    op_id=entry.op_id).outcome == "undone"
    assert original.exists() and not renamed.exists()
    assert token not in changes.undo.records


def test_token_can_only_be_used_by_its_origin_workspace(files, home: Path):  # noqa: F811
    changes = files[0].changes
    path = home / "inbox/folder"
    binding = bind_workspace("budget")
    try:
        token = changes.direct({"action": "create_folder", "path": str(path)})["undo_token"]
    finally:
        reset_workspace(binding)
    binding = bind_workspace("other")
    try:
        with pytest.raises(ValueError, match="workspace"):
            changes.reverse(token)
    finally:
        reset_workspace(binding)
    assert path.is_dir() and token in changes.undo.records


def test_rewinding_an_approved_plan_updates_the_origin_receipt(files, home: Path, task):  # noqa: F811
    from tests.unit.test_files_plan_undo import _apply, _undo

    journal, task_id = task
    source = home / "inbox/notes"
    target = home / "archive/notes"
    source.write_text("meeting")
    plan = _apply(files, [{"op": "move", "from": str(source), "to": str(target)}])
    result, = _undo(files, plan)
    assert result.outcome == "undone" and source.read_text() == "meeting"
    op, = journal._live[task_id].record.ops
    assert op.status == "undone" and op.undone_by == "owner"
    assert _undo(files, plan) == []


@pytest.mark.parametrize("state", ["missing", "unidentified", "replaced"])
def test_token_refuses_when_the_completed_mutation_cannot_be_identified(tmp_path, state):
    from agent_host.adapters.tools.files.undo import UndoStore

    path = tmp_path / "copy"
    path.write_text("created by the operation")
    landed = path.stat()
    identity = (landed.st_dev, landed.st_ino)
    path.rename(tmp_path / "saved copy")
    if state != "missing":
        path.write_text("subsequent owner file")
    store = UndoStore()
    token = store.add("copy", path, expected_identity=None if state == "unidentified" else identity)
    with pytest.raises(ValueError, match="changed after"):
        store.get(token)
    if state != "missing":
        assert path.read_text() == "subsequent owner file"


def test_model_undo_receipt_cannot_adopt_a_replacement_between_move_and_capture(
        tmp_path, task):  # noqa: F811
    from agent_host.adapters.tools.files.recording import record_model_undo
    from agent_host.adapters.tools.files.undo import HashBudget, capture_undo_fingerprint
    from agent_host.contracts.types.receipts import UndoSpec

    journal, task_id = task
    acted_on = tmp_path / "renamed"
    restored = tmp_path / "original"
    acted_on.write_text("task data")
    landed = capture_undo_fingerprint(acted_on, HashBudget.per_call()).fingerprint
    origin = UndoSpec("move_back", str(acted_on), str(restored), landed, 1000)
    acted_on.rename(restored)
    restored.rename(tmp_path / "owner copy")
    restored.write_text("different owner data")
    record_model_undo(origin, trashed_to=None, now_ms=1000)
    reversal, = journal._live[task_id].record.ops
    assert reversal.status == "done"
    assert reversal.undo.not_undoable == "changed" and reversal.undo.fingerprint is None
    assert restored.read_text() == "different owner data"
