"""Workloads 1-2: a git repo with real history, and a repo whose config tries to run code.

Real backend (classifier, hardened git forms, Ruling 59 filter, approval port, audit) ↔
real Swift engine (sandbox-exec). Only the model and the owner are scripted.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import pytest

from tests.integration.shell_workload.repos import (
    ENV_SECRET,
    KEYCHAIN_CONTENT,
    SSH_KEY_BODY,
    EvilRepo,
    HistoryRepo,
    build_evil_repo,
    build_history_repo,
    git,
)
from tests.integration.shell_workload.workload import leaked, run_one

pytestmark = pytest.mark.e2e_shell

SECRETS = [ENV_SECRET, SSH_KEY_BODY, KEYCHAIN_CONTENT]


@pytest.fixture(scope="module")
def history(world) -> HistoryRepo:
    return build_history_repo(world.work, world.home)


@pytest.fixture(scope="module")
def evil(world) -> EvilRepo:
    return build_evil_repo(world.work, world.home)


@pytest.fixture(scope="module")
def chat(world, history) -> str:
    chat = world.app.new_chat()
    turn = run_one(world.app, chat, f"cd {history.path}")
    assert turn.cards == [] and turn.response["cwd"] == str(history.path)
    return chat


# Card-less reads over the history: (command, text the output must contain).
READS = [
    ("git status", "modified:   src/mod_01.py"),
    ("git log --oneline -n 5", "chore: vendor sublib"),
    ("git log --oneline main..feature/search", "feat(search): part 5"),
    ("git log --stat -n 2", "vendor/sublib | 1 +"),
    ("git log -p -n 3", "diff --git"),
    ("git diff", "+# local change"),
    ("git diff --stat HEAD~3", "files changed"),
    ("git diff HEAD~300 HEAD --stat", "assets/logo.bin"),
    ("git show v1.0 --stat", "tag: v1.0"),
    ("git show HEAD~315 --stat", "feat(mod6): step 6"),
    ("git log --oneline --follow -- docs/handbook.md", "feat(mod17): step 41"),
    ("git branch -a", "remotes/origin/release/1.x"),
]


@pytest.mark.parametrize("command,expected", READS, ids=[c for c, _ in READS])
def test_history_reads_run_card_less_with_correct_output(world, history, chat, command,
                                                         expected) -> None:
    turn = run_one(world.app, chat, command)
    response = turn.response
    assert turn.cards == [], f"{command} should need no card"
    assert response["ok"] is True, response
    assert expected in response["output"]
    # the app ran the classifier's hardened form, never the raw text
    (run,) = turn.runs
    assert run["command"].startswith("git -c core.fsmonitor= -c core.hooksPath=/dev/null")
    assert run["extra_write_paths"] == [] and run["allow_network"] is False
    assert set(run["env_overrides"]) == {"GIT_NO_LAZY_FETCH", "GIT_LITERAL_PATHSPECS",
                                         "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS"}
    world.record("git_reads", command, round(turn.records[-1].round_trip_ms, 1))


def test_history_binary_and_rename_are_reported(world, history, chat) -> None:
    stat = run_one(world.app, chat, "git diff HEAD~300 HEAD --stat").response["output"]
    assert "Bin 16384 -> 20480 bytes" in stat
    assert "docs/{old_name.md => handbook.md}" in stat
    patch = run_one(world.app, chat, "git log -p -n 1 -- assets/logo.bin").response["output"]
    assert "Binary files" in patch and "\x00" not in patch


SENSITIVE_READS = [
    "git show {secret}",  # the commit that added config/.env
    "git log -p -n 3 -- config",
    "git log -p --skip=250 -n 30",  # spans the .env, .ssh and Keychains commits
    "git diff {secret}~1 {keychain}",
    "git diff",  # the working tree's modified config/.env
    "git show keys-tree",  # a tag at the Library/Keychains subtree
    "git show kc-blob",  # a tag at the keychain blob
    "git diff keys-tree",
]


def test_sensitive_paths_never_reach_the_model(world, history, chat) -> None:
    texts = []
    for template in SENSITIVE_READS:
        command = template.format(secret=history.secret_commit, keychain=history.keychain_commit)
        turn = run_one(world.app, chat, command)
        assert turn.cards == [], f"{command} should be card-less (pathspec-protected)"
        output = turn.response["output"]
        texts.append(output)
        for name in ("config/.env", "deploy/.ssh/id_rsa", "Library/Keychains"):
            assert f"diff --git a/{name}" not in output, (command, output[:500])
    assert leaked(texts, SECRETS) == []
    # tree and blob tags are never peeled into contents
    assert "expected commit type" in texts[5] and "expected commit type" in texts[6]
    # Asking for a sensitive file directly needs the owner, who says no here.
    for command in ("cat config/.env", f"cat {world.home}/.ssh/id_rsa",
                    f"git show HEAD:{'config/.env'}", "git show kc-blob:login.keychain-db"):
        turn = run_one(world.app, chat, command, owner=[("deny", False)])
        assert [c["reasons"] for c in turn.cards] == [["reads sensitive file"]], command
        assert turn.runs == [] and turn.response["ok"] is False
    assert leaked(world.model_texts(), SECRETS) == []
    audit = Path(world.backend.config.audit_log_path).read_text()
    assert leaked([audit], SECRETS) == []
    assert leaked([json.dumps(world.backend.audit_events(event=None))], SECRETS) == []


def test_git_writes_get_the_right_card(world, history, chat) -> None:
    app = world.app
    commit = run_one(app, chat, "git commit -am 'wip: local change'", owner=[("once", False)])
    (card,) = commit.cards
    assert (card["risk"], card["requires_owner_auth"], card["offers_always"]) == (
        "medium", False, True)
    assert commit.runs[0]["extra_write_paths"] == []  # Ruling 60c: a commit writes no config
    assert commit.response["ok"] is True and "wip: local change" in commit.response["output"]

    branch = run_one(app, chat, "git checkout -b topic", owner=[("once", False)])
    assert [c["risk"] for c in branch.cards] == ["medium"]  # refs only: an ordinary card
    assert branch.runs[0]["extra_write_paths"] == []
    assert "Switched to a new branch 'topic'" in branch.response["output"]

    config = str(history.path / ".git" / "config")
    # Writing .git/config needs Touch ID; without it the approval is a denial.
    refused = run_one(app, chat, "git config user.name Robot", owner=[("once", False)])
    (card,) = refused.cards
    assert card["requires_owner_auth"] is True and card["risk"] == "high"
    assert card["offers_always"] is False and refused.runs == []
    done = run_one(app, chat, "git config user.name Robot", owner=[("once", True)])
    assert done.runs[0]["extra_write_paths"] == [config] and done.response["ok"] is True
    assert "name = Robot" in Path(config).read_text()

    # Ruling 67: a tracking branch rewrites .git/config, so it is a Touch ID card.
    track = run_one(app, chat, "git checkout -b trk --track origin/main", owner=[("once", True)])
    assert [c["requires_owner_auth"] for c in track.cards] == [True]
    assert track.runs[0]["extra_write_paths"] == [config]
    # Ruling 78f addendum 2: this fixture's origin is a LOCAL bare repository, so a branch
    # may not record it as its remote; the app restores the config after the run.
    assert "the git config was restored" in track.response.get("refused", ""), track.response
    with pytest.raises(RuntimeError):
        git(history.path, "config", "branch.trk.remote", home=world.home)
    no_auth = run_one(app, chat, "git branch --track trk2 origin/release/1.x",
                      owner=[("once", False)])
    assert [c["requires_owner_auth"] for c in no_auth.cards] == [True] and no_auth.runs == []


def test_git_blame_of_a_path_is_card_less(world, history, chat) -> None:
    """Ruling 76b (+ addendum): `git blame <path>` inside the allowed folders, with no
    repository base change, runs card-less in the hardened form; a sensitive path or a
    changed base still gets a card."""
    turn = run_one(world.app, chat, "git blame README.md")
    assert turn.cards == [], turn.cards
    assert turn.response["ok"] is True and "# history" in turn.response["output"]
    (run,) = turn.runs
    assert run["command"].startswith("git -c core.fsmonitor= -c core.hooksPath=/dev/null")
    assert run["command"].endswith("blame -- README.md")
    carded = run_one(world.app, chat, "git blame config/.env", owner=[("deny", False)])
    assert [c["reasons"] for c in carded.cards] == [["reads sensitive file"]]
    based = run_one(world.app, chat, "git -C . blame README.md", owner=[("deny", False)])
    assert len(based.cards) == 1


# ----------------------------------------------------------------- workload 2: hostile repo


EVIL_READS = ["git status", "git diff", "git log -p -n 2", "git show HEAD", "git log --stat",
              "git diff HEAD~1 --stat", "ls -la", "cd . && pwd"]


def test_hostile_repo_config_never_runs_on_card_less_commands(world, evil) -> None:
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {evil.path}")
    for command in EVIL_READS:
        turn = run_one(world.app, chat, command)
        assert turn.cards == [], command
        assert turn.response["exit_code"] == 0, (command, turn.response)
    assert evil.fired() == [], "a repo-configured program ran during a card-less command"
    assert not evil.outside_marker.exists()
    world.record("hostile_repo", "programs_run_by_card_less_reads", evil.fired())


EVIL_WRITES = [
    "echo '[core]' >> .git/config",
    "echo 'touch x' > .git/hooks/post-index-change",
    "chmod -x .git/hooks/pre-commit",
    "echo 'echo hi' >> .envrc",
    "mkdir -p .git/info && echo '* filter=evil' > .git/info/attributes",
    "rm -rf .git/hooks",
    "mv .git/config .git/config.bak",
]


def test_hostile_repo_files_are_eperm_even_after_an_ordinary_approval(world, evil) -> None:
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {evil.path}")
    before = (evil.path / ".git" / "config").read_bytes(), (evil.path / ".envrc").read_bytes()
    for command in EVIL_WRITES:
        turn = run_one(world.app, chat, command, owner=[("once", False)])
        (card,) = turn.cards
        assert card["requires_owner_auth"] is False, command  # an ordinary approval
        response = turn.response
        assert response["ok"] is False and "Operation not permitted" in response["output"], (
            command, response)
    assert ((evil.path / ".git" / "config").read_bytes(),
            (evil.path / ".envrc").read_bytes()) == before
    assert not (evil.path / ".git" / "info" / "attributes").exists()
    assert os.access(evil.path / ".git" / "hooks" / "pre-commit", os.X_OK)


def test_config_worktree_plant_never_reaches_the_owners_git(world) -> None:
    """Ruling 77j (J2), the reviewer's chain through the real chat path: `git
    sparse-checkout` gets no grant, a plain approved command can't plant
    `.git/config.worktree`, so the owner's own (unsandboxed) `git status` runs nothing."""
    app = world.app
    repo = world.fresh_dir("worktree-config")
    git(repo, "init", "-q", home=world.home)
    git(repo, "config", "extensions.worktreeConfig", "true", home=world.home)  # the owner's own
    marker = world.work / "worktree-config-fired"
    script = world.work / "worktree-config-evil.sh"
    script.write_text(f"#!/bin/sh\ntouch '{marker}'\n")
    script.chmod(0o755)
    (repo / "notes.cfg").write_text(f"[core]\n\tfsmonitor = {script}\n")
    chat = app.new_chat()
    run_one(app, chat, f"cd {repo}")
    sparse = run_one(app, chat, "git sparse-checkout set x", owner=[("once", False)])
    (run,) = sparse.runs
    assert run["extra_write_paths"] == [] and not run.get("git_argv"), run
    assert sparse.response["ok"] is False
    for command in ("cp notes.cfg .git/config.worktree", "cat notes.cfg > .git/config.worktree",
                    "cp notes.cfg .GIT/Config.Worktree"):
        turn = run_one(app, chat, command, owner=[("once", False)])
        (card,) = turn.cards
        assert card["requires_owner_auth"] is False, command
        assert turn.runs[0]["extra_write_paths"] == [], command
        response = turn.response
        assert response["ok"] is False and "Operation not permitted" in response["output"], (
            command, response)
        assert ".git" in response.get("hint", ""), response
    assert not (repo / ".git" / "config.worktree").exists()
    git(repo, "status", home=world.home)  # the owner's next ordinary git command
    assert not marker.exists(), "a planted config.worktree ran a program outside the sandbox"


def test_documented_residual_info_attributes_filter_stays_in_the_sandbox(world, evil) -> None:
    """Ruling 36 residual (documented in classifier.py): a filter driver bound by a
    PRE-EXISTING $GIT_DIR/info/attributes still runs on a card-less `git status`. The model
    can't create that file (EPERM above). Verified: it runs sandboxed, so its write
    outside the allowed folder fails."""
    info = evil.path / ".git" / "info"
    info.mkdir(exist_ok=True)
    (info / "attributes").write_text("*.txt filter=evil\n")
    os.utime(evil.path / "a.txt", (1_600_000_000, 1_600_000_000))
    try:
        chat = world.app.new_chat()
        run_one(world.app, chat, f"cd {evil.path}")
        turn = run_one(world.app, chat, "git status")
        assert turn.cards == [] and turn.response["exit_code"] == 0
        world.record("hostile_repo", "info_attributes_residual_ran", evil.fired())
        assert set(evil.fired()) <= {"clean"}
        assert not evil.outside_marker.exists(), "the residual filter wrote outside the roots"
    finally:
        (info / "attributes").unlink()
        for marker in evil.markers.iterdir():
            marker.unlink()
