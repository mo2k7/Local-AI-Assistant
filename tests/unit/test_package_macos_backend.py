from pathlib import Path
import subprocess

import pytest

from scripts import package_macos_backend as installer


def test_clean_install_copies_only_required_tracked_inputs(tmp_path, monkeypatch):
    repo = tmp_path / "source"
    repo.mkdir()
    subprocess.run(["git", "init", "-q", repo], check=True)
    required = {
        *installer.EXTRA_FILES, "agent_host/main.py", "schemas/files.json",
        "agent_host/plugin.py", "schemas/nested/example.json",
    }
    tracked_state = {"agent_host/private.json", "schemas/owner.key", ".env"}
    for name in required | tracked_state | {"agent_host/local_only.py"}:
        asset = repo / name
        asset.parent.mkdir(parents=True, exist_ok=True)
        asset.write_text("synthetic")
    subprocess.run(["git", "add", "-f", "--", *sorted(required | tracked_state)], cwd=repo, check=True)
    monkeypatch.setattr(installer, "REPO", repo)
    payload = tmp_path / "payload"
    payload.mkdir()
    installer.copy_payload(payload, "ab" * 32)
    actual = {p.relative_to(payload).as_posix() for p in payload.rglob("*") if p.is_file()}
    assert actual == required | {"runtime-id"}
    assert (payload / "runtime-id").read_bytes() == b"ab" * 32 + b"\n"

    (repo / "agent_host/plugin.py").unlink()
    (repo / "agent_host/plugin.py").symlink_to(repo / ".env")
    with pytest.raises(ValueError, match="regular tracked file"):
        installer.copy_payload(payload, "ab" * 32)


def test_failed_bundle_check_keeps_previous_payload(tmp_path, monkeypatch):
    app = tmp_path / "AI Agent.app"
    resources = app / "Contents/Resources"
    dest = resources / "Backend"
    dest.mkdir(parents=True)
    marker = dest / "runtime-id"
    marker.write_text("previous")
    monkeypatch.setattr(installer, "copy_payload", lambda *args: None)

    def fail_check(staged: Path, _python: Path):
        assert staged != dest
        raise ValueError("synthetic verification failure")

    monkeypatch.setattr(installer, "verify_payload", fail_check)
    with pytest.raises(ValueError, match="synthetic verification failure"):
        installer.assemble_bundle(app, "ab" * 32, tmp_path / "python")
    assert marker.read_text() == "previous"
    assert list(resources.iterdir()) == [dest]
