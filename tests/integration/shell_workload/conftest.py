"""Fixtures for the realistic shell workload suite (Ruling 44c, Task W1).

One backend (the real ``run_server``) and one Swift harness (the real shell engine) are
shared by the whole suite: building and starting them is the expensive part. Everything
they touch lives under one temp root: a fake HOME, the allowed folder, the engine's
TMPDIR, the audit log and the backend's state. The owner's real home, dotfiles and login
Keychain are never used (the Keychain helpers are replaced with ones that fail loudly).
The app is never launched, and nothing needs the network.
"""

from __future__ import annotations

import base64
import json
import os
import shutil
import time
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest

from tests.integration.shell_workload.harness_build import HarnessUnavailable, build_harness
from tests.integration.shell_workload.workload import (
    Backend,
    HarnessApp,
    Owner,
    ScriptedModel,
    free_port,
    processes_under,
)

REPO = Path(__file__).resolve().parents[3]
TOKEN = "shell-workload-token"
SYSTEM_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"


def pytest_configure(config: pytest.Config) -> None:
    config.addinivalue_line(
        "markers",
        "e2e_shell: realistic shell workloads, real backend <-> real Swift engine (no app)",
    )


@dataclass
class World:
    root: Path
    home: Path
    work: Path
    backend: Backend
    app: HarnessApp
    owner: Owner
    metrics: dict[str, Any] = field(default_factory=dict)
    capabilities: list[str] = field(default_factory=lambda: ["shell", "shell.install_protection.v1"])

    def restart_backend(self) -> None:
        # Per-test autouse fixtures replace token/key settings after this package
        # fixture starts. Reuse this world's stable identity when reconstructing
        # the server, just as a real restart reuses its persisted token and key.
        with pytest.MonkeyPatch.context() as identity:
            identity.setenv("AI_AGENT_IPC_AUTH_TOKEN", TOKEN)
            identity.setenv("AI_AGENT_IPC_RATE_LIMIT", "100000")
            identity.setenv("AI_AGENT_ENV", "")
            # Per-test Python-home isolation is intentionally stricter than the
            # package fixture's HOME. Rebuild this world's backend against its
            # explicitly owned temporary home, never the owner's native home.
            identity.setattr(Path, "home", classmethod(lambda _cls: self.home))
            identity.setattr("agent_host.memory.keychain._load_from_keychain", lambda: b"w" * 32)
            self.backend.restart()

    def record(self, section: str, key: str, value: Any) -> None:
        """A measured number or observation for the evidence report."""
        self.metrics.setdefault(section, {})[key] = value

    def model_texts(self) -> list[str]:
        """Every shell response any model turn has received so far, as JSON text."""
        with ScriptedModel.lock:
            return [json.dumps(r.response) for r in ScriptedModel.records if r.response]

    def fresh_dir(self, name: str) -> Path:
        path = self.work / name
        if path.exists():
            shutil.rmtree(path)
        path.mkdir(parents=True)
        return path


class _ReloadManager:
    version = 1

    async def start(self) -> None:
        return None

    async def stop(self) -> None:
        return None

    def on_reload(self, _cb: Any) -> None:
        return None


def _forbidden_keychain(*_args: Any, **_kwargs: Any) -> Any:
    raise AssertionError("the shell workload suite must never touch the login Keychain")


@pytest.fixture(scope="session")
def harness_binary() -> Path:
    try:
        return build_harness()
    except HarnessUnavailable as exc:
        pytest.skip(f"shell workload harness unavailable: {exc}")


@pytest.fixture(scope="package")
def world(harness_binary: Path, tmp_path_factory: pytest.TempPathFactory) -> Iterator[World]:
    """The backend + harness for this package only: its patches (HOME, PATH, the scripted
    model) are undone before any other test package runs."""
    from agent_host import main as main_module
    from agent_host.config import Config
    from agent_host.ipc import hot_reload as hot_reload_module
    from agent_host.ipc import server as server_module

    real_home = Path(os.path.expanduser("~")).resolve()
    root = tmp_path_factory.mktemp("shellwl").resolve()
    assert real_home not in root.parents, "the suite's temp root must not be in the real home"
    home = root / "home"
    work = home / "work"
    for path in (work, root / "tmp", root / "state", root / "audit"):
        path.mkdir(parents=True, exist_ok=True)
    (home / ".gitconfig").write_text("[user]\n\tname = Dev Person\n\temail = dev@example.com\n"
                                     "[init]\n\tdefaultBranch = main\n")

    mp = pytest.MonkeyPatch()
    mp.setenv("HOME", str(home))
    mp.setenv("PATH", SYSTEM_PATH)
    mp.setenv("AI_AGENT_IPC_AUTH_TOKEN", TOKEN)
    # The scripted owner sends prompts and card answers far faster than a person, which
    # the connection's request limit (30 per 10 s) would refuse. The burst workload puts
    # the production limit back to check the shell replies are exempt from it.
    mp.setenv("AI_AGENT_IPC_RATE_LIMIT", "100000")
    mp.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", base64.b64encode(b"w" * 32).decode("ascii"))
    mp.setattr("agent_host.memory.keychain._load_from_keychain", lambda: b"w" * 32)
    mp.setattr("agent_host.memory.keychain._persist_to_keychain", _forbidden_keychain)
    mp.setattr("agent_host.memory.keychain._run_security", _forbidden_keychain)
    mp.setattr(main_module, "GeminiClient", ScriptedModel)
    mp.setattr(main_module, "_preload_plan_mode_nlp_classifier",
               lambda _logger: "pytest-stub-model")
    mp.setattr(hot_reload_module, "init_reload_manager", lambda **_k: _ReloadManager())

    class _Server(server_module.IPCServer):
        latest: Any = None

        def __init__(self, *args: Any, **kwargs: Any) -> None:
            super().__init__(*args, **kwargs)
            type(self).latest = self

    mp.setattr(server_module, "IPCServer", _Server)

    config = Config(
        gemini_api_key="test-key",
        schemas_dir=REPO / "schemas",
        audit_log_path=root / "audit" / "audit.log",
        memory_root=root / "state" / "memory",
        allowed_roots=[work],
    )
    backend = Backend(main_module.run_server, config, free_port(), _Server)
    owner = Owner()
    app: HarnessApp | None = None
    try:
        backend.start()
        app = HarnessApp(
            harness_binary, port=backend.port, token=TOKEN, owner=owner,
            log_path=root / "harness.stderr.log",
            env={"HOME": str(home), "TMPDIR": str(root / "tmp") + "/", "PATH": SYSTEM_PATH,
                 "LANG": "en_US.UTF-8"},
        )
        app.wait_ready()
        world = World(root=root, home=home, work=work, backend=backend, app=app, owner=owner)
        app.register(world.capabilities)
        yield world
    finally:
        status = app.status() if app is not None and app.proc.poll() is None else {}
        exit_code = app.close() if app is not None else None
        backend.stop()
        mp.undo()
        # Nothing the suite started may outlive it (jobs, servers, sandboxed shells).
        deadline = time.monotonic() + 5
        leftovers = processes_under(str(root))
        while leftovers and time.monotonic() < deadline:
            time.sleep(0.2)
            leftovers = processes_under(str(root))
        metrics = world.metrics if "world" in locals() else {}
        metrics["teardown"] = {
            "harness_exit_code": exit_code, "processes_left": len(leftovers),
            "app_rpcs_sent": status.get("sent"), "app_rpcs_refused": status.get("failed"),
        }
        out = os.environ.get("SHELL_WORKLOAD_METRICS")
        if out:
            Path(out).write_text(json.dumps(metrics, indent=2, sort_keys=True))
        assert not leftovers, f"processes left behind: {[p[:300] for p in leftovers]}"
        assert exit_code == 0, f"the harness did not end its sessions cleanly ({exit_code})"
