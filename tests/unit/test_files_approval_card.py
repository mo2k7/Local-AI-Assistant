"""What the owner sees on the files apply card (Lane B files M1, M2)."""

from pathlib import Path

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools.files import FilesPlugin


@pytest.fixture
def plugin(tmp_path: Path) -> FilesPlugin:
    return FilesPlugin(plan_store=InMemoryPlanStore(), allowed_roots=[tmp_path])


def _card(plugin: FilesPlugin, ops: list[dict]):
    plan = plugin.execute({"action": "propose", "ops": ops}).unwrap()
    _digest, request = plugin.changes.review(plan["plan_id"])
    return plan, request


@pytest.mark.parametrize("op", ["move", "copy", "rename"])
def test_overwrite_is_high_risk(plugin: FilesPlugin, tmp_path: Path, op: str) -> None:
    (tmp_path / "draft.txt").write_text("new")
    (tmp_path / "final.txt").write_text("owner's existing final")
    _plan, request = _card(plugin, [{
        "op": op, "from": str(tmp_path / "draft.txt"), "to": str(tmp_path / "final.txt"),
        "overwrite_policy": "overwrite",
    }])
    assert request.risk == "high"


def test_plain_move_stays_medium(plugin: FilesPlugin, tmp_path: Path) -> None:
    (tmp_path / "a.txt").write_text("a")
    (tmp_path / "Archive").mkdir()
    _plan, request = _card(plugin, [
        {"op": "move", "from": str(tmp_path / "a.txt"), "to": str(tmp_path / "Archive/a.txt")}
    ])
    assert request.risk == "medium"


@pytest.mark.parametrize("trick", ["‮", "⁦", "⁩", "​", "‍", "﻿"])
def test_invisible_and_bidi_characters_are_escaped(
    plugin: FilesPlugin, tmp_path: Path, trick: str
) -> None:
    (tmp_path / "invoice.pdf").write_text("x")
    destination = tmp_path / f"invoice{trick}fdp.exe"
    plan, request = _card(plugin, [
        {"op": "move", "from": str(tmp_path / "invoice.pdf"), "to": str(destination)}
    ])
    assert trick not in request.detail
    assert f"\\u{ord(trick):04x}" in request.detail
    assert all(trick not in line for line in plan["diff_lines"])
    # Ordinary non-ASCII names stay readable.
    (tmp_path / "Résumé.pdf").write_text("x")
    _plan, readable = _card(plugin, [
        {"op": "move", "from": str(tmp_path / "Résumé.pdf"), "to": str(tmp_path / "CV.pdf")}
    ])
    assert "Résumé.pdf" in readable.detail
