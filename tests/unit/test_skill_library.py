"""The skill library (global + project folders) and the owner's skill state store."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import stat
from pathlib import Path

import pytest

from agent_host.adapters.skills.library import FileSkillLibrary
from agent_host.adapters.skills.state_store import JsonSkillStateStore
from agent_host.contracts.ports.skills import SkillFileError
from agent_host.contracts.types.skills import SkillMode, SkillScope, SkillState


def write_skill(skills_dir: Path, name: str, *, description: str = "Use it.",
                modes: str = "", extra: dict[str, str] | None = None) -> Path:
    folder = skills_dir / name
    folder.mkdir(parents=True)
    front = f"name: {name}\ndescription: {description}\n" + (f"modes: {modes}\n" if modes else "")
    (folder / "SKILL.md").write_text(f"---\n{front}---\nBody of {name}.\n")
    for rel, text in (extra or {}).items():
        (folder / rel).parent.mkdir(parents=True, exist_ok=True)
        (folder / rel).write_text(text)
    return folder


@pytest.fixture
def layout(tmp_path: Path) -> tuple[Path, Path]:
    home = tmp_path / "home"
    project = tmp_path / "Projects" / "chem-lab"
    write_skill(home / ".aiagent" / "skills", "alpha", modes="[code]",
                extra={"scripts/run.sh": "echo\n"})
    write_skill(project / ".aiagent" / "skills", "beta")
    return home, project


def _library(home: Path, *roots: Path, clock=None) -> FileSkillLibrary:
    return FileSkillLibrary(home / ".aiagent" / "skills", lambda: list(roots),
                            **({"clock": clock} if clock else {}))


def test_global_and_project_skills_listed_with_keys_and_labels(layout) -> None:
    home, project = layout
    records = {r.meta.name: r for r in _library(home, project).records()}
    alpha, beta = records["alpha"].meta, records["beta"].meta
    assert alpha.key == "global:alpha" and alpha.scope is SkillScope.GLOBAL
    assert alpha.root_label == "Global" and alpha.modes == (SkillMode.CODE,)
    assert alpha.has_scripts and alpha.files == ("SKILL.md", "scripts/run.sh")
    root_hash = hashlib.sha256(os.path.realpath(project).encode()).hexdigest()[:16]
    assert beta.key == f"project:{root_hash}:beta" and beta.scope is SkillScope.PROJECT
    assert beta.root_label == "chem-lab" and not beta.has_scripts
    assert records["beta"].body == "Body of beta.\n" and records["beta"].problem is None
    assert len(alpha.content_hash) == 64


def test_duplicate_name_marked_invalid(layout, tmp_path: Path) -> None:
    home, project = layout
    other = tmp_path / "other"
    write_skill(other / ".aiagent" / "skills", "alpha")
    records = _library(home, project, other).records()
    dupes = [r for r in records if r.meta.name == "alpha"]
    assert [r.meta.scope for r in dupes] == [SkillScope.GLOBAL, SkillScope.PROJECT]
    assert dupes[0].problem is None
    assert dupes[1].problem == "Another skill already uses this name."


def test_library_cache_refreshes_after_ttl(layout) -> None:
    home, project = layout
    now = [0.0]
    library = _library(home, project, clock=lambda: now[0])
    assert len(library.records()) == 2
    write_skill(home / ".aiagent" / "skills", "gamma")
    assert len(library.records()) == 2
    now[0] = 2.5
    assert len(library.records()) == 3


def test_read_file_walks_from_the_root_without_links(layout, tmp_path: Path) -> None:
    home, project = layout
    library = _library(home, project)
    beta = next(r.meta for r in library.records() if r.meta.name == "beta")
    assert library.read_file(beta, "SKILL.md").startswith(b"---")
    moved = tmp_path / "moved"
    shutil.move(str(project / ".aiagent"), moved)
    (project / ".aiagent").symlink_to(moved, target_is_directory=True)
    with pytest.raises(SkillFileError):
        library.read_file(beta, "SKILL.md")


def test_rescan_returns_none_when_the_folder_is_gone(layout) -> None:
    home, project = layout
    library = _library(home, project)
    beta = next(r.meta for r in library.records() if r.meta.name == "beta")
    assert library.rescan(beta) is not None
    shutil.rmtree(project / ".aiagent" / "skills" / "beta")
    assert library.rescan(beta) is None


def test_read_file_fails_closed_for_an_unknown_skill(layout, tmp_path: Path) -> None:
    from dataclasses import replace

    home, project = layout
    library = _library(home, project)
    beta = next(r.meta for r in library.records() if r.meta.name == "beta")
    forged = replace(beta, key="project:0000000000000000:beta")  # real folder, unknown key
    with pytest.raises(SkillFileError):
        library.read_file(forged, "SKILL.md")


def test_rescan_keeps_the_guards_and_the_duplicate_check(layout, tmp_path: Path) -> None:
    home, project = layout
    other = tmp_path / "other"
    write_skill(other / ".aiagent" / "skills", "alpha")
    library = _library(home, project, other)
    dupe = next(r for r in library.records() if r.meta.name == "alpha" and r.problem)
    rescanned = library.rescan(dupe.meta)
    assert rescanned is not None and rescanned.problem == "Another skill already uses this name."
    beta = next(r.meta for r in library.records() if r.meta.name == "beta")
    moved = tmp_path / "moved"
    shutil.move(str(project / ".aiagent"), moved)
    (project / ".aiagent").symlink_to(moved, target_is_directory=True)
    assert library.rescan(beta) is None


def test_state_store_roundtrip_atomic_0600(tmp_path: Path) -> None:
    path = tmp_path / "state" / "skills-state.json"
    store = JsonSkillStateStore(path)
    assert store.load() == {}
    states = {"global:alpha": SkillState(enabled=False, workspaces={"proj": True},
                                         approved_hash=None, uses=3, last_used_ms=7,
                                         source="zip"),
              "project:abc:beta": SkillState(approved_hash="h" * 64)}
    store.save(states)
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert JsonSkillStateStore(path).load() == states
    assert [p.name for p in path.parent.iterdir()] == ["skills-state.json"]


@pytest.mark.parametrize("content", [
    "not json", json.dumps({"version": 99, "skills": {}}), json.dumps({"version": 1}),
    json.dumps({"version": 1, "skills": {"k": {"uses": "many"}}}), json.dumps([1, 2]),
])
def test_state_store_corrupt_file_resets_safely(tmp_path: Path, content: str) -> None:
    path = tmp_path / "skills-state.json"
    path.write_text(content)
    assert JsonSkillStateStore(path).load() == {}
    assert any(p.name.startswith("skills-state.json.corrupt-") for p in tmp_path.iterdir())
