"""Unit tests for tool execution runtime."""

from tests.conftest import apply_files_for_test


from pathlib import Path
import pytest
from agent_host.adapters.tools.files.operation_engine import FileOperationEngine as ApplyOpsPlugin
from agent_host.tools.executor import ToolExecutionError, ToolExecutor
from tests.conftest import build_tool_executor


def _make_executor(tmp_path: Path, *, enable_open_item: bool = False) -> ToolExecutor:
    return build_tool_executor(tmp_path, enable_open_item=enable_open_item)


def test_search_files_finds_matches(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    target = tmp_path / "project" / "python_notes.txt"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("hello")
    result = executor.execute("files", {"action": "find", **{"query": "python", "limit": 5}})
    assert result["ok"] is True
    matches = result["output"]["results"]
    assert any((item["path"] == str(target.resolve()) for item in matches))


def test_search_files_excludes_noisy_spotlight_paths(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    noisy_file = (
        tmp_path
        / "Pictures"
        / "Photos Library.photoslibrary"
        / "database"
        / "search"
        / "Spotlight"
        / "clientstatesmetafile"
    )
    noisy_file.parent.mkdir(parents=True, exist_ok=True)
    noisy_file.write_text("noise")
    good_file = tmp_path / "Documents" / "gemini_document_manual.md"
    good_file.parent.mkdir(parents=True, exist_ok=True)
    good_file.write_text("good")
    result = executor.execute(
        "files", {"action": "find", **{"query": "gemini file document man", "limit": 10}}
    )
    matches = [item["path"] for item in result["output"]["results"]]
    assert str(good_file.resolve()) in matches
    assert str(noisy_file.resolve()) not in matches


def test_plan_and_apply_ops_move_file(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    src = tmp_path / "inbox" / "draft.txt"
    dest = tmp_path / "archive" / "draft.txt"
    src.parent.mkdir(parents=True, exist_ok=True)
    src.write_text("data")
    plan = executor.execute(
        "files",
        {"action": "propose", **{"ops": [{"op": "move", "from": str(src), "to": str(dest)}]}},
    )
    assert plan["ok"] is True
    plan_id = plan["output"]["plan_id"]
    applied = apply_files_for_test(executor, {"plan_id": plan_id})
    assert applied["ok"] is True
    assert applied["output"]["failed"] == 0
    assert not src.exists()
    assert dest.exists()


def test_apply_ops_delete_moves_to_trash_by_default(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor = _make_executor(tmp_path)
    source = tmp_path / "inbox" / "delete_me.txt"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_text("payload")
    trash_dir = tmp_path / ".test-trash"
    monkeypatch.setattr(ApplyOpsPlugin, "_trash_directory", staticmethod(lambda: trash_dir))
    plan = executor.execute(
        "files", {"action": "propose", **{"ops": [{"op": "delete", "from": str(source)}]}}
    )
    plan_id = plan["output"]["plan_id"]
    applied = apply_files_for_test(executor, {"plan_id": plan_id})
    assert applied["ok"] is True
    result_entry = applied["output"]["results"][0]
    assert result_entry["ok"] is True
    assert result_entry["delete_mode"] == "trash"
    trashed_path = Path(str(result_entry["trash_path"]))
    assert not source.exists()
    assert trashed_path.exists()
    assert trashed_path.read_text() == "payload"


def test_apply_ops_delete_trash_collision_gets_unique_name(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor = _make_executor(tmp_path)
    source = tmp_path / "inbox" / "duplicate.txt"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_text("new")
    trash_dir = tmp_path / ".test-trash"
    trash_dir.mkdir(parents=True, exist_ok=True)
    existing = trash_dir / "duplicate.txt"
    existing.write_text("old")
    monkeypatch.setattr(ApplyOpsPlugin, "_trash_directory", staticmethod(lambda: trash_dir))
    plan = executor.execute(
        "files", {"action": "propose", **{"ops": [{"op": "delete", "from": str(source)}]}}
    )
    applied = apply_files_for_test(executor, {"plan_id": plan["output"]["plan_id"]})
    result_entry = applied["output"]["results"][0]
    trashed_path = Path(str(result_entry["trash_path"]))
    assert result_entry["delete_mode"] == "trash"
    assert trashed_path.exists()
    assert trashed_path != existing
    assert trashed_path.read_text() == "new"
    assert existing.read_text() == "old"


def test_apply_ops_delete_hard_delete_opt_in_env_var(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor = _make_executor(tmp_path)
    source = tmp_path / "inbox" / "remove_forever.txt"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_text("x")
    trash_dir = tmp_path / ".test-trash"
    monkeypatch.setattr(ApplyOpsPlugin, "_trash_directory", staticmethod(lambda: trash_dir))
    monkeypatch.setenv("AI_AGENT_ENABLE_HARD_DELETE", "1")
    plan = executor.execute(
        "files", {"action": "propose", **{"ops": [{"op": "delete", "from": str(source)}]}}
    )
    applied = apply_files_for_test(executor, {"plan_id": plan["output"]["plan_id"]})
    result_entry = applied["output"]["results"][0]
    assert result_entry["delete_mode"] == "trash"
    assert not source.exists()
    assert not trash_dir.exists()


def test_apply_ops_unknown_plan_raises(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    with pytest.raises(ToolExecutionError, match="Unknown or expired plan_id"):
        apply_files_for_test(executor, {"plan_id": "plan-missing"})


def test_apply_ops_copy_with_rename_conflict_policy_preserves_existing(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    src = tmp_path / "inbox" / "report.txt"
    dest = tmp_path / "archive" / "report.txt"
    src.parent.mkdir(parents=True, exist_ok=True)
    dest.parent.mkdir(parents=True, exist_ok=True)
    src.write_text("new")
    dest.write_text("old")
    plan = executor.execute(
        "files",
        {
            "action": "propose",
            **{
                "ops": [
                    {"op": "copy", "from": str(src), "to": str(dest), "overwrite_policy": "rename"}
                ]
            },
        },
    )
    applied = apply_files_for_test(executor, {"plan_id": plan["output"]["plan_id"]})
    assert applied["ok"] is True
    assert dest.read_text() == "old"
    copy_target = Path(applied["output"]["results"][0]["dest"])
    assert copy_target.exists()
    assert copy_target.read_text() == "new"
    assert copy_target != dest


def test_apply_ops_stop_on_error_skips_remaining_operations(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    valid_src = tmp_path / "inbox" / "keep_me.txt"
    valid_dest = tmp_path / "archive" / "keep_me.txt"
    valid_src.parent.mkdir(parents=True, exist_ok=True)
    valid_src.write_text("payload")
    plan = executor.execute(
        "files",
        {
            "action": "propose",
            **{
                "ops": [
                    {
                        "op": "move",
                        "from": str(tmp_path / "missing.txt"),
                        "to": str(tmp_path / "x.txt"),
                    },
                    {"op": "move", "from": str(valid_src), "to": str(valid_dest)},
                ]
            },
        },
    )
    applied = apply_files_for_test(
        executor, {"plan_id": plan["output"]["plan_id"], "stop_on_error": True}
    )
    assert applied["ok"] is False
    assert applied["output"]["failed"] == 1
    assert applied["output"]["skipped"] == 1
    assert valid_src.exists()
    assert not valid_dest.exists()


def test_apply_ops_idempotency_key_replays_without_reexecution(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    src = tmp_path / "inbox" / "draft.txt"
    dest = tmp_path / "archive" / "draft.txt"
    src.parent.mkdir(parents=True, exist_ok=True)
    src.write_text("data")
    plan = executor.execute(
        "files",
        {"action": "propose", **{"ops": [{"op": "move", "from": str(src), "to": str(dest)}]}},
    )
    plan_id = plan["output"]["plan_id"]
    first = apply_files_for_test(executor, {"plan_id": plan_id})
    second = apply_files_for_test(executor, {"plan_id": plan_id})
    assert first["ok"] is True
    assert second["ok"] is True
    assert second["output"]["idempotent_replay"] is True
    assert dest.exists()
    assert not src.exists()


def test_open_item_rejected_when_disabled(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path, enable_open_item=False)
    item = tmp_path / "file.txt"
    item.write_text("x")
    with pytest.raises(ToolExecutionError, match="Unsupported tool"):
        executor.execute("open_item", {"path": str(item)})
