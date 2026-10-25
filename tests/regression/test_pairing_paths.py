"""New sealed pairing storage stays denied even under a configured shared parent."""

import shlex

import pytest

from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
from agent_host.adapters.tools._path_security import build_blocked_set, normalize_user_path
from agent_host.adapters.tools.files import FilesPlugin
from agent_host.adapters.tools.shell.classifier import SENSITIVE_READ_REASON, classify
from agent_host.contracts.types.result import Failure


@pytest.mark.parametrize("name", ["credential.bin", ".pending-fixture", "credential.bin.damaged"])
def test_pairing_storage_is_blocked_for_files_and_prompt_and_carded_for_shell(tmp_path, name):
    home = tmp_path / "home"
    home.mkdir()
    secret = home / "pairing" / name
    secret.parent.mkdir()
    secret.write_text("fixture-pairing-secret")
    blocked = build_blocked_set(home=home, memory_root=home / "memory", allowed_roots=[home])
    result = normalize_user_path(str(secret), allowed_roots=[home], must_exist=True, blocked=blocked)
    assert isinstance(result, Failure) and result.error.context["reason"] == "blocked_path"
    plugin = FilesPlugin(allowed_roots=[home], plan_store=InMemoryPlanStore(), blocked=blocked)
    result = plugin.execute({"action": "read", "path": str(secret)})
    assert isinstance(result, Failure) and result.error.context["reason"] == "blocked_path"
    assessment = classify("cat " + shlex.quote(str(secret)), cwd=home,
                          allowed_roots=[home], home=home, blocked=blocked)
    assert SENSITIVE_READ_REASON in assessment.reasons
    assert not assessment.read_only and not assessment.offers_always
    assert not blocked.match(str(home / "ordinary.txt"))
