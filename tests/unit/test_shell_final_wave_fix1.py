"""Final fix wave, lane S, fix round 1: Rulings 84a (no planted HEAD outside .git), 84b (the
network card's honest text) and 84c (iCloud Drive / CloudStorage grants, app side).

The cross-language rules are pinned by tests/fixtures/shell/grant_rules.json; the app's twins
are in ui/Tests/AIAgentUITests/ShellTests/GrantRulesFixtureTests.swift and
ShellBareRepoPlantTests.swift (real sandbox-exec).
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.classifier import (
    HEAD_NAME_REASON,
    NETWORK_CARD_TEXT,
    classify,
    head_write_denied,
)
from agent_host.adapters.tools.shell.computer_use import (
    HEAD_NAME_REFUSAL,
    assess_for_computer_use,
)
from tests.unit.test_shell_tool import Harness, h  # noqa: F401  (the plugin harness fixture)

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "shell"


def _rules() -> dict:
    return json.loads((FIXTURES / "grant_rules.json").read_text())


# --- Ruling 84a: no file named HEAD outside a git folder ---------------------------------


def test_backend_applies_the_shared_head_name_rule() -> None:
    cases = _rules()["head_name_paths"]
    for path in cases["denied"]:
        assert head_write_denied(path), path
    for path in cases["allowed"]:
        assert not head_write_denied(path), path


@pytest.fixture
def world(tmp_path: Path) -> tuple[Path, Path]:
    home = tmp_path.resolve() / "home"
    proj = home / "proj"
    (proj / ".git").mkdir(parents=True)
    return home, proj


@pytest.mark.parametrize("command", [
    "printf 'ref: refs/heads/main\\n' > HEAD",
    "touch head",
    "mkdir Head",
    "ln -s .git/HEAD HEAD",
    "cp .git/HEAD HEAD",
    "mv notes.txt sub/HEAD",
])
def test_a_head_write_inside_the_roots_is_flagged_and_never_granted(world, command) -> None:
    home, proj = world
    (proj / "sub").mkdir()
    r = classify(command, cwd=proj, allowed_roots=[proj], home=home)
    assert HEAD_NAME_REASON in r.reasons, r
    assert not any(Path(p).name.lower() == "head" for p in r.outside_writes), r


def test_a_head_write_outside_the_roots_gets_no_grant(world) -> None:
    home, proj = world
    other = home / "other"
    other.mkdir()
    r = classify(f"cp notes.txt '{other}/HEAD'", cwd=proj, allowed_roots=[proj], home=home)
    assert HEAD_NAME_REASON in r.reasons and r.outside_writes == (), r
    docs = home / "Library" / "Mobile Documents" / "com~apple~CloudDocs"
    docs.mkdir(parents=True)
    r = classify(f"cp notes.txt '{docs}/HEAD'", cwd=proj, allowed_roots=[proj], home=home)
    assert HEAD_NAME_REASON in r.reasons and r.outside_writes == (), r


@pytest.mark.parametrize("command", [
    "touch head.txt HEADER HEAD.md ahead",
    "echo x > .git/HEAD",
    "mkdir -p HEADS && touch HEADS/x",
])
def test_ordinary_names_and_git_s_own_head_are_not_flagged(world, command) -> None:
    home, proj = world
    r = classify(command, cwd=proj, allowed_roots=[proj], home=home)
    assert HEAD_NAME_REASON not in r.reasons, r


def test_computer_use_refuses_a_head_write(world) -> None:
    home, proj = world
    result = assess_for_computer_use("touch HEAD", cwd=str(proj), allowed_roots=[proj], home=home)
    assert result == HEAD_NAME_REFUSAL
    assert "HEAD" in HEAD_NAME_REFUSAL and "nothing was run" in HEAD_NAME_REFUSAL


# --- Ruling 84b: the network card says servers are reachable from the LAN -----------------


def test_network_card_text_is_the_ruled_text() -> None:
    assert NETWORK_CARD_TEXT == (
        "uses the network; servers it starts can be reached from other devices on your network")


@pytest.mark.asyncio
async def test_network_card_says_servers_are_reachable_from_the_network(h: Harness) -> None:  # noqa: F811
    await h.run("curl https://example.com")
    reasons = list(h.approver.requests[0].reasons)
    assert reasons == [NETWORK_CARD_TEXT + " (curl)"], reasons
    assert not any("local servers" in r for r in reasons)


# --- Ruling 84c: inside iCloud Drive / CloudStorage, a grant is an ordinary one -------------


@pytest.mark.parametrize("folder", ["Mobile Documents/com~apple~CloudDocs", "CloudStorage/Dropbox"])
def test_a_write_into_cloud_storage_is_an_ordinary_grant(tmp_path, folder) -> None:
    home = tmp_path.resolve() / "home"
    docs = home / "Library" / folder / "Reports"
    docs.mkdir(parents=True)
    (home / "proj").mkdir()
    r = classify(f"cp a.txt '{docs}/a.txt'", cwd=home / "proj", allowed_roots=[home / "proj"],
                 home=home)
    assert r.refusal is None and r.outside_writes == (str(docs / "a.txt"),), r
    # the .git, direnv and HEAD rules still apply there
    (docs / "repo" / ".git").mkdir(parents=True)
    for target, reason in [(".git/config", "repository's .git folder"), ("HEAD", HEAD_NAME_REASON)]:
        r = classify(f"cp a.txt '{docs}/repo/{target}'", cwd=home / "proj",
                     allowed_roots=[home / "proj"], home=home)
        assert any(reason in x for x in r.reasons) and r.outside_writes == (), (target, r)
