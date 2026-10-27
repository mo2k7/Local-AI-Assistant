"""Skill folders: confined scanning and reads that never follow a link or leave the folder."""

from __future__ import annotations

import os
from pathlib import Path

import pytest

from agent_host.adapters.skills.fs import (
    SkillPathError,
    content_hash,
    read_skill_file,
    scan_skill_folder,
    scan_skills_dir,
)
from agent_host.contracts.types.skills import MAX_FILES, MAX_SKILL_BYTES


def _skill_md(name: str, description: str = "Use it.") -> str:
    return f"---\nname: {name}\ndescription: {description}\n---\nSteps.\n"


def make_skill(base: Path, name: str, files: dict[str, str | bytes] | None = None,
               *, skill_md: str | None = None) -> Path:
    folder = base / name
    folder.mkdir(parents=True)
    (folder / "SKILL.md").write_text(skill_md if skill_md is not None else _skill_md(name))
    for rel, content in (files or {}).items():
        path = folder / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content)
    return folder


@pytest.fixture
def skill(tmp_path: Path) -> Path:
    folder = make_skill(tmp_path / "skills", "lab-report",
                        {"template.md": "# Template\n", "scripts/run.sh": "echo hi\n"})
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "secret.txt").write_text("secret")
    (folder / "link.md").symlink_to(outside / "secret.txt")
    (folder / "refs").symlink_to(outside, target_is_directory=True)
    os.mkfifo(folder / "pipe")
    (folder / "big.bin").write_bytes(b"x" * 300)
    return folder


@pytest.mark.parametrize("rel", [
    "../other/SKILL.md", "/etc/hosts", "scripts/../../outside/secret.txt", "link.md",
    "refs/secret.txt", "pipe", "big.bin", "a\\b", "", "scripts//run.sh", "./SKILL.md",
    "scripts/", "nul\x00.md", "missing.md",
])
def test_skill_file_refuses_escape(skill: Path, rel: str) -> None:
    with pytest.raises(SkillPathError):
        read_skill_file(skill, rel, max_bytes=256)


def test_skill_file_refuses_a_hard_link(tmp_path: Path) -> None:
    folder = make_skill(tmp_path, "alpha")
    outside = tmp_path / "outside.txt"
    outside.write_text("secret")
    os.link(outside, folder / "linked.txt")
    with pytest.raises(SkillPathError):
        read_skill_file(folder, "linked.txt", max_bytes=1024)
    scanned = scan_skill_folder(folder)
    assert scanned.problem is not None and "hard link" in scanned.problem


def test_scan_reads_each_file_once_and_hashes_those_bytes(tmp_path: Path, monkeypatch) -> None:
    import hashlib

    from agent_host.adapters.skills import fs

    folder = make_skill(tmp_path, "alpha", {"scripts/run.sh": "echo 1\n"})
    reads: list[str] = []
    real = fs.read_skill_file

    def counting(base: Path, rel: str, *, max_bytes: int) -> bytes:
        reads.append(rel)
        return real(base, rel, max_bytes=max_bytes)

    monkeypatch.setattr(fs, "read_skill_file", counting)
    scanned = fs.scan_skill_folder(folder)
    assert sorted(reads) == ["SKILL.md", "scripts/run.sh"]
    assert scanned.file_digests == {
        "SKILL.md": hashlib.sha256((folder / "SKILL.md").read_bytes()).hexdigest(),
        "scripts/run.sh": hashlib.sha256(b"echo 1\n").hexdigest(),
    }


def test_read_skill_file_reads_regular_files(skill: Path) -> None:
    assert read_skill_file(skill, "scripts/run.sh", max_bytes=256) == b"echo hi\n"


def test_read_skill_file_refuses_a_linked_skill_folder(tmp_path: Path) -> None:
    real = make_skill(tmp_path, "real")
    (tmp_path / "alias").symlink_to(real, target_is_directory=True)
    with pytest.raises(SkillPathError):
        read_skill_file(tmp_path / "alias", "SKILL.md", max_bytes=1024)


def test_scan_lists_regular_files_only_and_skips_symlinked_skill_dirs(tmp_path: Path) -> None:
    skills = tmp_path / "skills"
    make_skill(skills, "alpha", {"notes/a.md": "a", ".DS_Store": b"\0"})
    elsewhere = make_skill(tmp_path / "elsewhere", "beta")
    (skills / "beta").symlink_to(elsewhere, target_is_directory=True)
    (skills / "loose-file.md").write_text("ignored")
    (skills / ".hidden").mkdir()
    scanned = scan_skills_dir(skills)
    assert [s.name for s in scanned] == ["alpha"]
    assert scanned[0].problem is None
    assert scanned[0].files == ("SKILL.md", "notes/a.md")
    assert scanned[0].frontmatter is not None and scanned[0].body == "Steps.\n"


def test_scan_skips_a_linked_skills_dir_or_guard(tmp_path: Path) -> None:
    real = tmp_path / "real-skills"
    make_skill(real, "alpha")
    (tmp_path / "skills").symlink_to(real, target_is_directory=True)
    assert scan_skills_dir(tmp_path / "skills") == []
    home = tmp_path / "home"
    home.mkdir()
    (home / ".aiagent").symlink_to(tmp_path, target_is_directory=True)
    (tmp_path / "skills2").mkdir()
    assert scan_skills_dir(home / ".aiagent" / "skills2", guard=(home / ".aiagent",)) == []
    assert scan_skills_dir(tmp_path / "missing") == []


@pytest.mark.parametrize(("setup", "problem"), [
    (lambda base: make_skill(base, "bad", skill_md="no frontmatter"), "frontmatter"),
    (lambda base: make_skill(base, "folder-name", skill_md=_skill_md("other-name")), "folder"),
    (lambda base: make_skill(base, "many", {f"f{i}.md": "x" for i in range(MAX_FILES)}),
     "files"),
    (lambda base: make_skill(base, "huge", {"blob.bin": b"x" * (MAX_SKILL_BYTES + 1)}),
     "MB"),
    (lambda base: (base / "empty").mkdir(parents=True), "SKILL.md"),
    (lambda base: (make_skill(base, "latin") / "SKILL.md").write_bytes(b"\xff\xfe"), "UTF-8"),
    (lambda base: (make_skill(base, "linked") / "x").symlink_to("/etc/hosts"), "link"),
    (lambda base: make_skill(base, "deep", {"a/b/c/d/e/f.md": "x"}), "deep"),
])
def test_scan_reports_problems_without_raising(tmp_path: Path, setup, problem: str) -> None:
    base = tmp_path / "skills"
    base.mkdir()
    setup(base)
    [scanned] = scan_skills_dir(base)
    assert scanned.problem is not None and problem in scanned.problem
    assert scanned.frontmatter is None or "folder" in problem


def test_content_hash_changes_with_any_file_and_ignores_mtime(tmp_path: Path) -> None:
    folder = make_skill(tmp_path, "alpha", {"scripts/run.sh": "echo 1\n"})
    first = scan_skill_folder(folder)
    os.utime(folder / "SKILL.md", (1, 1))
    assert scan_skill_folder(folder).content_hash == first.content_hash
    (folder / "scripts" / "run.sh").write_text("echo 2\n")
    second = scan_skill_folder(folder)
    assert second.content_hash != first.content_hash
    (folder / "scripts" / "extra.sh").write_text("")
    assert scan_skill_folder(folder).content_hash != second.content_hash
    assert content_hash(folder, second.files) == second.content_hash
