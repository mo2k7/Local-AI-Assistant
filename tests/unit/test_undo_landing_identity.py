"""A later occupant of a newly published name never acquires the original undo right."""

from pathlib import Path

import pytest

from tests.unit.test_files_plan_undo import _apply, files, home  # noqa: F401
from tests.unit.test_files_recording import _record, task  # noqa: F401


@pytest.mark.parametrize("kind", ["copy", "move", "delete", "overwrite"])
def test_plan_receipt_uses_the_identity_at_landing(kind, files, home: Path, task, monkeypatch):  # noqa: F811
    journal, task_id = task
    source = home / "inbox/message"
    destination = home / "archive/message"
    source.write_text("Original")
    op = {"op": kind, "from": str(source)}
    if kind != "delete":
        op["to"] = str(destination)
    if kind == "overwrite":
        destination.write_text("Old message")
        op.update(op="copy", overwrite_policy="overwrite")
    engine = files[0].changes.engine
    record_event = engine._journal
    expected_phase = "after_overwrite_cleanup" if kind == "overwrite" else "after_mutation"
    changed = []

    def owner_replaces_item(event):
        if event["phase"] == expected_phase:
            path = Path(event.get("trashed_to") or event["dest"])
            path.rename(path.with_name("original item"))
            path.write_text("Another file")
            changed.append(path)
        record_event(event)

    monkeypatch.setattr(engine, "_journal", owner_replaces_item)
    _apply(files, [op])
    entries = _record(journal, task_id).ops
    entry = next(item for item in entries if item.destination == str(changed[0]))
    assert entry.undo.not_undoable == "changed"
    assert entry.undo.fingerprint is None
    assert changed[0].read_text() == "Another file"


def test_direct_create_uses_identity_of_new_folder(files, home: Path, task, monkeypatch):  # noqa: F811
    journal, task_id = task
    folder = home / "inbox/Folder"
    engine = files[0].changes.engine
    record_event = engine._journal

    def owner_replaces_folder(event):
        if event["phase"] == "after_mutation":
            folder.rename(folder.with_name("Original Folder"))
            folder.mkdir()
        record_event(event)

    monkeypatch.setattr(engine, "_journal", owner_replaces_folder)
    result = files[1].execute("files", {"action": "create_folder", "path": str(folder)})
    assert result["ok"]
    [entry] = _record(journal, task_id).ops
    assert entry.undo.not_undoable == "changed"
    assert entry.undo.fingerprint is None
    token = result["output"]["undo_token"]
    assert files[0].changes.undo.records[token].spec.not_undoable == "changed"
