"""Guards for the suite's environment isolation (see tests/conftest.py).

A developer ``.env`` once leaked into the test process via ``load_dotenv()``
and the planner tests rotated sentinel hashes into the tracked hash-pin store.
"""

from __future__ import annotations

import os
from pathlib import Path

import dotenv

from tests.conftest import REPO_ROOT, guarded_file_digests


def test_dotenv_loading_is_disabled(tmp_path: Path) -> None:
    env_file = tmp_path / ".env"
    env_file.write_text("AI_AGENT_ISOLATION_CANARY=leaked\n", encoding="utf-8")

    assert os.environ.get("PYTHON_DOTENV_DISABLED") == "1"
    assert dotenv.load_dotenv(env_file) is False
    assert "AI_AGENT_ISOLATION_CANARY" not in os.environ


def test_main_load_dotenv_is_neutered() -> None:
    import agent_host.main as main_module

    before = dict(os.environ)
    main_module.load_dotenv()
    assert dict(os.environ) == before


def test_writable_security_stores_point_outside_repo() -> None:
    for name in (
        "AI_AGENT_UNIFIED_PLANNING_HASH_PIN_STORE",
        "AI_AGENT_MEMORY_ROOT",
        "AI_AGENT_AUDIT_LOG_PATH",
    ):
        value = os.environ.get(name)
        assert value, f"{name} must be pinned to a temp dir during tests"
        assert not Path(value).resolve().is_relative_to(REPO_ROOT), name


def test_hash_pin_rotation_settings_are_not_inherited() -> None:
    for name in (
        "AI_AGENT_UNIFIED_PLANNING_HASH_PIN",
        "AI_AGENT_UNIFIED_PLANNING_HASH_PIN_AUTO_ROTATE",
        "AI_AGENT_UNIFIED_PLANNING_HASH_PIN_STORE_HMAC_KEY",
    ):
        assert name not in os.environ, name


def test_guarded_security_files_are_tracked() -> None:
    # Only tracked files can be required here. The hash-pin store is a gitignored
    # runtime file (absent in a clean checkout), so it is guarded only when present.
    digests = guarded_file_digests()
    assert (
        "agent_host/adapters/tools/browse_web/data/browse_security_attestation.json"
        in digests
    )
    store = REPO_ROOT / ".ai-agent-security" / "unified_planning_hash_store.json"
    if store.is_file():
        assert ".ai-agent-security/unified_planning_hash_store.json" in digests


def test_guarded_globs_cover_the_runtime_hash_pin_store(tmp_path: Path) -> None:
    store = tmp_path / ".ai-agent-security" / "unified_planning_hash_store.json"
    store.parent.mkdir()
    store.write_text("{}", encoding="utf-8")

    assert ".ai-agent-security/unified_planning_hash_store.json" in guarded_file_digests(
        tmp_path
    )
