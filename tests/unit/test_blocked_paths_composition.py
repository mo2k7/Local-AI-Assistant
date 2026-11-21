"""P0 custom storage locations must deny secrets without denying shared folders."""

import logging
from pathlib import Path

from agent_host.adapters.tools._path_security import build_blocked_set, install_root
from agent_host.composition import build_blocked_paths
from agent_host.config import Config


def test_memory_root_parent_dedicated_is_blocked_whole(tmp_path):
    memory = tmp_path / "state/memory"
    blocked = build_blocked_set(home=tmp_path / "home", memory_root=memory)
    assert blocked.match(str(memory.parent / "x"))
    assert blocked.match(str(tmp_path / "ordinary")) is None


def test_memory_root_parent_shared_blocks_children_only(tmp_path, caplog):
    home = tmp_path / "home"
    with caplog.at_level(logging.WARNING):
        blocked = build_blocked_set(home=home, memory_root=home / "mem")
    for name in ("mem/x", "shell/allow.bin", "folders.bin", "receipts/a.bin"):
        assert blocked.match(str(home / name)), name
    assert blocked.match(str(home / "Documents/ok.txt")) is None
    assert "shared" in caplog.text


def test_dedicated_sealed_store_folders_are_blocked_under_shared_parent(tmp_path):
    home = tmp_path / "home"
    blocked = build_blocked_set(home=home, memory_root=home / "mem")
    for folder in ("permissions", "rules", "folders", "privacy", "owner_auth", "pairing"):
        for name in ("settings.bin", "settings.bin.damaged", ".pending-fixture"):
            assert blocked.match(str(home / folder / name)), (folder, name)
    assert blocked.match(str(home / "Documents/ordinary.txt")) is None


def test_audit_parent_shared_blocks_log_and_rotations_only(tmp_path):
    home = tmp_path / "home"
    blocked = build_blocked_set(home=home, audit_log_path=home / "audit.log")
    assert blocked.match(str(home / "audit.log"))
    assert blocked.match(str(home / "audit.1761.jsonl"))
    assert blocked.match(str(home / "audit.1000011-abcd.20261025_120000-fixture.jsonl"))
    assert blocked.match(str(home / "audit.fixture.pending"))
    assert blocked.match(str(home / "auditor.txt")) is None


def test_root_inside_blocked_logs_error_and_refuses(tmp_path, monkeypatch, caplog):
    home = tmp_path / "home"
    monkeypatch.setenv("HOME", str(home))
    root = home / "Library/X"
    config = Config(gemini_api_key="fixture", memory_root=tmp_path / "state/memory",
                    audit_log_path=tmp_path / "audit/audit.log", allowed_roots=[root])
    with caplog.at_level(logging.ERROR):
        blocked = build_blocked_paths(config)
    assert blocked.match(str(root / "x"))
    assert "always-blocked" in caplog.text


def test_temp_dir_parent_is_shared(tmp_path):
    import tempfile

    parent = Path(tempfile.gettempdir()).resolve()
    blocked = build_blocked_set(home=tmp_path / "home", memory_root=parent / "mem")
    assert blocked.match(str(parent)) is None
    assert blocked.match(str(parent / "ordinary-fixture.txt")) is None


def test_install_root_is_blocked(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    config = Config(gemini_api_key="fixture", memory_root=tmp_path / "state/memory",
                    audit_log_path=tmp_path / "audit/audit.log", allowed_roots=[tmp_path])
    blocked = build_blocked_paths(config)
    assert blocked.match(str(install_root()))
    assert blocked.match(str(install_root() / ".env"))


def test_install_root_at_home_blocks_only_its_secrets(tmp_path):
    home = tmp_path / "home"
    blocked = build_blocked_set(home=home, install_root=home, env_files=[home / ".env"])
    assert blocked.match(str(home)) is None
    for name in (".env", "agent_host/x", ".ai-agent-security/x", "scripts/x", ".venv/x"):
        assert blocked.match(str(home / name)), name


def test_quarantined_store_copies_blocked_when_parent_shared(tmp_path):
    home = tmp_path / "home"
    blocked = build_blocked_set(home=home, memory_root=home / "mem")
    assert blocked.match(str(home / "rules.bin.damaged-1761"))
    assert blocked.match(str(home / "rules.binder")) is None


def test_real_virtualenv_target_is_blocked(tmp_path):
    root = tmp_path / "checkout"
    root.mkdir()
    environment = tmp_path / "private-env"
    environment.mkdir()
    (root / ".venv").symlink_to(environment, target_is_directory=True)
    blocked = build_blocked_set(home=tmp_path / "home", install_root=root)
    assert blocked.match(str(environment / "lib/inject.pth"))


def test_shell_write_protection_includes_real_virtualenv(tmp_path):
    from agent_host.adapters.tools._path_security import install_write_paths

    root = tmp_path / "checkout"
    root.mkdir()
    environment = tmp_path / "private-env"
    environment.mkdir()
    (root / ".venv").symlink_to(environment, target_is_directory=True)
    assert set(install_write_paths(root)) == {root, root / ".venv", environment}


def test_packaged_backend_protects_app_and_external_python_and_browser(tmp_path, monkeypatch):
    import sys

    from agent_host.adapters.tools._path_security import install_write_paths

    bundle = tmp_path / "Applications" / "AIAgent.app"
    root = bundle / "Contents/Resources/Backend"
    home = tmp_path / "home"
    runtimes = home / "Library/Application Support/AIAgent/InstalledRuntimes"
    shared = tmp_path / "relocated-runtime"
    venv = shared / ".venv"
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setattr(sys, "prefix", str(venv))
    denied = set(install_write_paths(root))
    assert {bundle, runtimes, venv} <= denied
    blocked = build_blocked_set(home=home, install_root=root)
    assert blocked.match(str(bundle / "Contents/MacOS/AIAgentApp"))
    assert blocked.match(str(venv / "lib/inject.pth"))
    assert blocked.match(str(runtimes / "test/browsers/test-script"))
    assert blocked.match(str(bundle.parent / "Other.app")) is None


def test_computer_shell_requires_install_protection_capability():
    from agent_host.contracts.types.computer_shell import ComputerShellContext, ComputerShellRights

    context = ComputerShellContext(allowed_roots=("/fixture/home",), home="/fixture/home",
        base_path="/usr/bin:/bin", redact=lambda text: text,
        assess=lambda *_: ComputerShellRights(), hard_denied_writes=("/fixture/backend",))
    old = context.for_capabilities({"shell"})
    assert old.assess is not None
    assert isinstance(old.assess("pwd", "/fixture/home"), str)
    assert context.for_capabilities({"shell.install_protection.v1"}) is context
    assert context.sandbox_payload()["hard_denied_writes"] == ["/fixture/backend"]


def test_other_allowed_root_is_not_blacked_out_by_storage_parent(tmp_path):
    blocked = build_blocked_set(home=tmp_path / "home", memory_root=tmp_path / "mem",
                                allowed_roots=[tmp_path / "docs"])
    assert blocked.match(str(tmp_path / "docs/x")) is None
    assert blocked.match(str(tmp_path / "mem/x"))
