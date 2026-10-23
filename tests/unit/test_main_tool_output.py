"""Tests for formatting executed tool output for user-visible responses."""

from __future__ import annotations

from agent_host.core.services.prompt_service import _format_tool_execution_output


def test_format_search_files_output_lists_paths() -> None:
    execution = {
        "tool": "files",
        "ok": True,
        "output": {
            "query": "python",
            "results": [
                {"path": "/Users/test/Documents/a.py"},
                {"path": "/Users/test/Desktop/b.py"},
            ],
            "truncated": False,
        },
    }

    content, summary = _format_tool_execution_output("files", execution)

    assert "Found 2 matching file(s)." in content
    assert "[a.py](file:///Users/test/Documents/a.py)" in content
    assert "[b.py](file:///Users/test/Desktop/b.py)" in content
    assert "(`/Users/test/Documents/a.py`)" in content
    assert summary


def test_format_search_files_output_empty_result_guides_user() -> None:
    execution = {
        "tool": "files",
        "ok": True,
        "output": {
            "query": "nonexistent",
            "results": [],
            "truncated": False,
        },
    }

    content, summary = _format_tool_execution_output("files", execution)

    assert "No files found." in content
    assert "Try a more specific" in content
    assert content == summary


def test_format_apply_ops_output_accepts_non_integer_indexes() -> None:
    execution = {
        "tool": "files",
        "ok": False,
        "output": {
            "plan_id": "plan-123",
            "applied": 0,
            "failed": 1,
            "skipped": 0,
            "results": [
                {
                    "index": "?",
                    "op": "move",
                    "ok": False,
                    "src": "/tmp/a.txt",
                    "error": "Invalid path",
                }
            ],
        },
    }

    content, summary = _format_tool_execution_output("files", execution)

    assert "**Operations Applied** — plan `plan-123`" in content
    assert "?. ❌ **move** `/tmp/a.txt` — Invalid path" in content
    assert summary


def test_format_files_info_is_human_readable() -> None:
    execution = {
        "tool": "files",
        "ok": True,
        "output": {"kind": "pdf", "size": 2_400_000, "modified": 0, "created": 0, "uti": None},
    }
    content, _ = _format_tool_execution_output("files", execution)
    assert content.startswith("pdf · 2.3 MB · modified ")


def test_format_files_read_puts_tables_back_in_place() -> None:
    execution = {
        "tool": "files",
        "ok": True,
        "output": {
            "kind": "docx", "truncated": False,
            "text": "Intro\n\n[Table 1]\n\nOutro",
            "tables": ["| A | B |\n| --- | --- |\n| 1 | 2 |"],
        },
    }
    content, _ = _format_tool_execution_output("files", execution)
    assert content == "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nOutro"


def test_format_files_read_places_a_continued_table() -> None:
    execution = {
        "tool": "files",
        "ok": True,
        "output": {
            "kind": "docx", "truncated": True,
            "text": "[Table 2, continued]\n\nAfter",
            "tables": ["| A |\n| --- |\n| 9 |"],
        },
    }
    content, _ = _format_tool_execution_output("files", execution)
    assert content.startswith("| A |\n| --- |\n| 9 |\n\nAfter")
