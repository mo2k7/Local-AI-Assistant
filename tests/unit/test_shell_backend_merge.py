"""Main's new shell entry points retain the backend-plan's P0 authority."""

import shlex

import pytest

from agent_host.adapters.tools._path_security import build_blocked_set
from agent_host.adapters.tools.shell.plugin import CAP_SHELL
from agent_host.contracts.types.computer_shell import SHELL_INSTALL_PROTECTION
from tests.unit.test_shell_jobs_upgrade import job_app
from tests.unit.test_shell_tool import h as _shell_harness_fixture

h = _shell_harness_fixture


@pytest.mark.asyncio
@pytest.mark.parametrize("operation", ["read", "cd"])
async def test_batch_preflight_uses_configured_blocked_locations(h, operation):
    private = h.proj / "custom-state"
    private.mkdir()
    target = private / "runtime.txt"
    target.write_text("fixture private state")
    blocked = build_blocked_set(home=h.home, memory_root=private / "memory",
                                allowed_roots=[h.home])
    h.plugin.configure(blocked=blocked)
    command = ("cat " + shlex.quote(str(target)) if operation == "read"
               else "cd " + shlex.quote(str(private)))
    result = await h.call({"action": "run_many", "commands": ["pwd", command]})
    assert not result["ok"]
    assert h.app.runs == [] and h.approver.requests == []


@pytest.mark.asyncio
@pytest.mark.parametrize("missing", ["engine", "capability", "policy"])
async def test_job_log_read_requires_current_install_protection(h, missing):
    job_app(h)
    job = await h.run("sleep 30", background=True)
    assert job["ok"]
    count = len(h.app.runs)
    if missing == "engine":
        h.caps.discard(CAP_SHELL)
    elif missing == "capability":
        h.caps.discard(SHELL_INSTALL_PROTECTION)
    else:
        h.client.hard_denied_writes = ()
    result = await h.call({"action": "logs", "job_id": job["job_id"]})
    assert not result["ok"]
    assert len(h.app.runs) == count
