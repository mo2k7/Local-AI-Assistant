"""Hardening tests for tool executor reliability and precision paths."""

from tests.conftest import apply_files_for_test


from pathlib import Path
import pytest
from agent_host.adapters.tools.files.operation_engine import FileOperationEngine as ApplyOpsPlugin
from agent_host.tools.executor import ToolExecutionError, ToolExecutor
from tests.conftest import build_tool_executor


def _make_executor(
    tmp_path: Path, *, enable_open_item: bool = False, search_scan_limit: int = 200
) -> ToolExecutor:
    return build_tool_executor(
        tmp_path, enable_open_item=enable_open_item, search_scan_limit=search_scan_limit
    )


def test_execute_returns_latency_envelope(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    target = tmp_path / "notes.txt"
    target.write_text("hello")
    result = executor.execute("files", {"action": "read", **{"path": str(target)}})
    assert result["ok"] is True
    assert isinstance(result["started_at"], float)
    assert isinstance(result["finished_at"], float)
    assert isinstance(result["latency_ms"], float)
    assert result["finished_at"] >= result["started_at"]
    assert result["latency_ms"] >= 0.0


def test_execute_rejects_non_mapping_arguments(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    with pytest.raises(ToolExecutionError, match="arguments must be an object"):
        executor.execute("files", ["bad-args"])


def test_search_files_rejects_bool_limit(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    with pytest.raises(ToolExecutionError, match="limit"):
        executor.execute("files", {"action": "find", **{"query": "notes", "limit": True}})


def test_plan_ops_handles_null_byte_path_without_crashing(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    with pytest.raises(ToolExecutionError, match="null byte"):
        executor.execute(
            "files", {"action": "propose", "ops": [{"op": "delete", "from": "name\x00hidden.txt"}]}
        )


def test_apply_ops_rejects_invalid_stop_on_error_type(tmp_path: Path) -> None:
    executor = _make_executor(tmp_path)
    src = tmp_path / "a.txt"
    dest = tmp_path / "b.txt"
    src.write_text("x")
    plan = executor.execute(
        "files",
        {"action": "propose", **{"ops": [{"op": "move", "from": str(src), "to": str(dest)}]}},
    )
    with pytest.raises(ToolExecutionError, match="stop_on_error"):
        apply_files_for_test(
            executor, {"plan_id": plan["output"]["plan_id"], "stop_on_error": "yes"}
        )


def test_apply_ops_overwrite_policy_overwrite_uses_trash(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor = _make_executor(tmp_path)
    src = tmp_path / "incoming.txt"
    dest = tmp_path / "archive" / "incoming.txt"
    trash = tmp_path / ".test-trash"
    dest.parent.mkdir(parents=True, exist_ok=True)
    src.write_text("new")
    dest.write_text("old")
    monkeypatch.setattr(ApplyOpsPlugin, "_trash_directory", staticmethod(lambda: trash))
    plan = executor.execute(
        "files",
        {
            "action": "propose",
            **{
                "ops": [
                    {
                        "op": "move",
                        "from": str(src),
                        "to": str(dest),
                        "overwrite_policy": "overwrite",
                    }
                ]
            },
        },
    )
    applied = apply_files_for_test(executor, {"plan_id": plan["output"]["plan_id"]})
    assert applied["ok"] is True
    entry = applied["output"]["results"][0]
    assert entry["ok"] is True
    assert entry["overwrite_policy"] == "overwrite"
    assert Path(entry["overwritten_destination_trashed_to"]).exists()
    assert dest.exists()
    assert dest.read_text() == "new"


def test_browse_web_rejects_insecure_tls_without_debug_flag(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    executor = _make_executor(tmp_path)
    monkeypatch.delenv("AI_AGENT_ALLOW_INSECURE_TLS", raising=False)
    with pytest.raises(ToolExecutionError, match="AI_AGENT_ALLOW_INSECURE_TLS"):
        executor.execute("browse_web", {"url": "https://example.com", "verify_ssl": False})
