"""Final fix wave, lane S (shell): Rulings 76, 78, 81d/81f, 82 and M1-M6.

The cross-language rules are pinned by tests/fixtures/shell/grant_rules.json; the app's
twins are in ui/Tests/AIAgentUITests/ShellTests/GrantRulesFixtureTests.swift and
ShellFinalWaveTests.swift.
"""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.classifier import NETWORK_CARD_TEXT
from agent_host.adapters.tools.shell.computer_use import assess_for_computer_use
from agent_host.contracts.types.computer_shell import ComputerShellRights
from tests.unit.test_shell_tool import Harness, h  # noqa: F401  (the plugin harness fixture)

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "shell"
ROOT = "/Users/fixture-home/proj"


def _rules() -> dict:
    return json.loads((FIXTURES / "grant_rules.json").read_text())


def _fill(text: str) -> str:
    return text.replace("{root}", ROOT).replace("{home}", "/Users/fixture-home")


def _git(*args: str, cwd: Path) -> str:
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True,
                          text=True, env={"PATH": "/usr/bin:/bin", "HOME": str(cwd),
                                          "GIT_CONFIG_NOSYSTEM": "1"}).stdout


# --- Ruling 78f (+ extension): recorded remotes are network URLs only -------------------


def test_remote_rules_match_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_parts import git_remote_problem

    cases = _rules()["git_remote_argv"]
    remotes = frozenset(cases["configured_remotes"])
    for argv in cases["accepted"]:
        assert git_remote_problem([_fill(a) for a in argv], remotes=remotes) is None, argv
    for argv in cases["refused"]:
        assert git_remote_problem([_fill(a) for a in argv], remotes=remotes) is not None, argv


def test_configured_remotes_parse_matches_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_parts import configured_remotes

    for case in _rules()["git_config_remotes"]["cases"]:
        assert configured_remotes(case["config"]) == frozenset(case["remotes"]), case["config"]


def test_configured_remotes_of_an_oversized_or_missing_config_is_empty(tmp_path) -> None:
    from agent_host.adapters.tools.shell.command_parts import (
        CONFIG_PARSE_LIMIT,
        configured_remotes_of,
    )

    config = tmp_path / "config"
    assert configured_remotes_of(str(config)) == frozenset()
    body = '[remote "origin"]\n\turl = https://e.com/r\n'
    config.write_text(body)
    assert configured_remotes_of(str(config)) == frozenset({"origin"})
    config.write_text(body + "#" * CONFIG_PARSE_LIMIT)
    assert configured_remotes_of(str(config)) == frozenset()


@pytest.fixture
def repo(tmp_path: Path) -> tuple[Path, Path]:
    home = tmp_path.resolve() / "home"
    repo = home / "proj"
    repo.mkdir(parents=True)
    _git("init", "-q", "-b", "main", cwd=repo)
    _git("remote", "add", "origin", "https://example.com/r.git", cwd=repo)
    return home, repo


def _cu(command: str, home: Path, cwd: Path) -> ComputerShellRights | str:
    return assess_for_computer_use(command, cwd=str(cwd), allowed_roots=[home], home=home)


def test_local_and_unknown_remotes_get_no_config_grant(repo) -> None:
    home, repo = repo
    (repo / "bare").mkdir()
    for command in ("git push -u bare main", "git fetch --set-upstream bare main",
                    "git pull --set-upstream bare main", "git config branch.main.remote bare",
                    f"git remote add local {repo}/bare", f"git remote add local file://{repo}/bare",
                    f"git remote set-url origin {repo}/bare",
                    f"git config remote.origin.pushurl {repo}/bare",
                    f"git push -u {repo}/bare main", "git push -u Origin main"):
        assert isinstance(_cu(command, home, repo), str), command
    for command in ("git push -u origin main", "git config branch.main.remote origin",
                    "git remote add up https://example.com/u.git",
                    "git push -u git@github.com:o/r.git main"):
        rights = _cu(command, home, repo)
        assert isinstance(rights, ComputerShellRights) and rights.git_argv, command


def test_chat_plan_gives_no_grant_for_a_local_remote(repo) -> None:
    from agent_host.adapters.tools.shell.command_parts import git_config_run

    home, repo = repo
    config = str(repo / ".git" / "config")
    assert isinstance(git_config_run("git push -u bare main", [config]), str)
    run = git_config_run("git push -u origin main", [config])
    assert not isinstance(run, str) and run.argv == ("git", "push", "-u", "origin", "main")


def test_local_clone_only_from_a_dot_git_backed_repo(tmp_path) -> None:
    from agent_host.adapters.tools.shell.command_parts import GitCreation, git_creation

    home = tmp_path.resolve() / "home"
    proj = home / "proj"
    proj.mkdir(parents=True)
    _git("init", "-q", "--bare", "src", cwd=proj)              # a bare repo not named *.git
    work = proj / "work"
    work.mkdir()
    _git("init", "-q", cwd=work)
    for source in ("src", f"{proj}/src", f"file://{proj}/src"):
        result = git_creation(f"git clone {source} cl", cwd=proj, roots=[home], home=home)
        assert isinstance(result, str), source
    for source in ("work", f"{proj}/work", f"{proj}/work/.git", f"file://{proj}/work"):
        result = git_creation(f"git clone {source} cl", cwd=proj, roots=[home], home=home)
        assert isinstance(result, GitCreation), (source, result)
        # The source is recorded as `<dir>/.git`, so a later push never falls back to
        # `<dir>` read as a bare repository (git's suffix search).
        assert result.argv[-2] == f"{proj}/work/.git", result.argv
    https = git_creation("git clone https://e.com/r.git cl", cwd=proj, roots=[home], home=home)
    assert isinstance(https, GitCreation) and https.network


# --- Ruling 82a: one command-text rule, refused by the backend before any card ------------


def test_command_text_rule_matches_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_text import (
        command_text_problem,
        normalise_newlines,
        sudo_element_problem,
    )

    cases = _rules()["command_text"]
    for text in cases["accepted"]:
        assert command_text_problem(normalise_newlines(text)) is None, repr(text)
    for text in cases["refused"]:
        assert command_text_problem(normalise_newlines(text)) is not None, repr(text)
    for raw, expected in cases["normalised"]:
        assert normalise_newlines(raw) == expected
        assert command_text_problem(expected) is None
    for element in cases["sudo_elements"]["accepted"]:
        assert sudo_element_problem(element) is None, repr(element)
    for element in cases["sudo_elements"]["refused"]:
        assert sudo_element_problem(element) is not None, repr(element)


def test_command_text_refusal_names_the_character() -> None:
    from agent_host.adapters.tools.shell.command_text import command_text_problem

    assert "U+202E" in (command_text_problem("echo ‮") or "")
    assert "carriage return" in (command_text_problem("echo a\rb") or "")


@pytest.mark.asyncio
async def test_backend_refuses_invisible_controls_before_any_card(h: Harness) -> None:  # noqa: F811
    for command in ("echo \u202ehi", "echo a\rb", "echo \u0085", "sudo ls \u200e"):
        result = await h.run(command)
        assert result["ok"] is False and "refused" in result, command
    assert h.approver.requests == [] and h.app.runs == []
    decisions = [d["decision"] for e, d in h.audit if d.get("phase") == "decision"]
    assert decisions == ["refused"] * 4


@pytest.mark.asyncio
async def test_emoji_and_crlf_commands_reach_the_card_and_the_app(h: Harness) -> None:  # noqa: F811
    await h.run("git commit -m 'feat: \u2728 add \u2764\ufe0f'")
    assert h.approver.requests[0].detail == "git commit -m 'feat: \u2728 add \u2764\ufe0f'"
    assert h.app.runs[0]["command"] == "git commit -m 'feat: \u2728 add \u2764\ufe0f'"
    result = await h.run("echo 'dev \U0001F468\u200d\U0001F4BB'\r\necho done\r\n")
    assert result["ok"] is True
    assert h.app.runs[-1]["command"] == "echo 'dev \U0001F468\u200d\U0001F4BB'\necho done"


# --- Ruling 82b: a foreground run can't leave background processes behind ---------------

BACKGROUNDING = ["npm run dev &", "python3 -m http.server 8000 &", "sleep 31 & echo started",
                 "nohup npm start > out.log 2>&1 &", "nohup ./serve", "setsid ./serve",
                 "./serve & disown", "(sleep 5 &); echo x", "a=1 nohup x", "cd s && npm start &"]
NOT_BACKGROUNDING = ["sleep 1 & sleep 2 & wait", "make a & make b; wait", "a && b", "cmd 2>&1",
                     "cmd &> log", "cmd |& tee log", "echo 'a & b'", "echo nohup", "ls",
                     "grep -n '&' f", "echo a\\&b"]


def test_backgrounding_commands_are_detected() -> None:
    from agent_host.adapters.tools.shell.command_parts import leaves_background_processes

    for command in BACKGROUNDING:
        assert leaves_background_processes(command), command
    for command in NOT_BACKGROUNDING:
        assert not leaves_background_processes(command), command


@pytest.mark.asyncio
async def test_foreground_background_idiom_is_refused_before_the_card(h: Harness) -> None:  # noqa: F811
    from agent_host.adapters.tools.shell.plugin import BACKGROUND_IDIOM_TEXT

    assert BACKGROUND_IDIOM_TEXT == ("Background processes are killed when the command ends; "
                                     "use background: true.")
    result = await h.run("npm run dev &")
    assert result["ok"] is False and result["refused"] == BACKGROUND_IDIOM_TEXT
    assert h.approver.requests == [] and h.app.runs == []
    # With background: true the same command goes to its (always shown) card.
    await h.run("npm run dev", background=True)
    assert len(h.approver.requests) == 1 and h.app.runs[0]["background"] is True


def test_computer_use_refuses_the_background_idiom(tmp_path) -> None:
    from agent_host.adapters.tools.shell.plugin import BACKGROUND_IDIOM_TEXT

    home = tmp_path.resolve()
    result = _cu("python3 -m http.server 8000 &", home, home)
    assert isinstance(result, str) and BACKGROUND_IDIOM_TEXT in result
    assert isinstance(_cu("sleep 1 & sleep 1 & wait", home, home), ComputerShellRights)


# --- Rulings 82d and 76c: an unanswered card is not a denial; a denial is sticky ---------


def _decisions(harness: Harness) -> list[str]:
    return [d["decision"] for _, d in harness.audit if d.get("phase") == "decision"]


@pytest.mark.asyncio
async def test_unanswered_card_tells_the_model_it_timed_out(h: Harness) -> None:  # noqa: F811
    from agent_host.adapters.tools.shell.plugin import APPROVAL_TIMEOUT_TEXT

    assert APPROVAL_TIMEOUT_TEXT == ("The owner didn't answer in time; the command didn't run. "
                                     "Ask again only if it's still needed.")
    h.approver.decisions = ["timeout"]
    result = await h.run("rm notes.txt")
    assert result["ok"] is False and result["output"] == APPROVAL_TIMEOUT_TEXT
    assert h.app.runs == [] and _decisions(h) == ["timeout"]
    # A timeout is never sticky: the same command in the same prompt gets a new card.
    h.approver.decisions = ["once"]
    await h.run("rm notes.txt")
    assert len(h.approver.requests) == 2 and len(h.app.runs) == 1


@pytest.mark.asyncio
async def test_a_denied_command_is_auto_denied_for_the_rest_of_the_prompt(h: Harness) -> None:  # noqa: F811
    from agent_host.adapters.tools.shell.plugin import STICKY_DENY_TEXT

    h.approver.decisions = ["deny"]
    first = await h.run("rm notes.txt")
    assert first["ok"] is False and "denied" in first["output"]
    again = await h.run("rm notes.txt")
    assert again["ok"] is False and again["output"] == STICKY_DENY_TEXT
    assert len(h.approver.requests) == 1 and h.app.runs == []
    assert _decisions(h) == ["deny", "sticky_deny"]
    # Another command, or the same one in the owner's next prompt, gets a card again.
    h.approver.decisions = ["once"]
    await h.run("rm other.txt")
    assert len(h.approver.requests) == 2
    await h.call({"action": "run", "command": "rm notes.txt"}, request_id="req-2")
    assert len(h.approver.requests) == 3


# --- Ruling 82f (+ S4b): a background job that already exited is reported, never "running" -


@pytest.mark.asyncio
async def test_background_job_that_exited_at_once_is_reported_not_started(h: Harness) -> None:  # noqa: F811
    h.app.output = "bash: nonexistent-program: command not found\n"
    h.app.done = {"exit_code": 127, "background_exited": True, "log_path": "/s/tmp/job-1.log"}
    result = await h.run("nonexistent-program --serve", background=True)
    assert result["ok"] is False and result["exit_code"] == 127
    assert "exited immediately with code 127" in result["output"]
    assert "command not found" in result["output"]
    assert result["log_path"] == "/s/tmp/job-1.log" and result["background"] is True
    assert "exited immediately" in result["summary"]
    jobs = await h.call({"action": "jobs"})
    assert jobs["jobs"] == []  # S4b: never listed as running


@pytest.mark.asyncio
async def test_background_job_without_a_pid_is_never_recorded(h: Harness) -> None:  # noqa: F811
    h.app.done = {"log_path": "/s/tmp/job-2.log"}  # an app that found no job and said nothing
    result = await h.run("sleep 100", background=True)
    assert result["ok"] is False and "no background job" in result["output"]
    assert (await h.call({"action": "jobs"}))["jobs"] == []


@pytest.mark.asyncio
async def test_job_status_carries_exit_codes(h: Harness) -> None:  # noqa: F811
    h.app.done = {"background_pid": 4242, "log_path": "/s/tmp/job-3.log"}
    started = await h.run("npm run dev", background=True)
    assert started["ok"] is True and started["log_path"] == "/s/tmp/job-3.log"
    job_id = started["job_id"]
    h.client.handle_jobs("app-1", {"session_id": "chat-1",
                                   "jobs": [{"run_id": job_id, "running": False, "exit_code": 1}]})
    (job,) = (await h.call({"action": "jobs"}))["jobs"]
    assert job["running"] is False and job["exit_code"] == 1 and job["log_path"].endswith(".log")


# --- Rulings 78b and 81f: every *.git folder, worktrees and modules; APFS folding --------


def test_bare_repositories_named_dot_git_are_protected_like_dot_git(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import GIT_PROTECTED_REASON, classify

    home = tmp_path.resolve()
    (home / "srv" / "Shared.git" / "hooks").mkdir(parents=True)
    for command in ("echo x > srv/Shared.git/hooks/pre-receive", "cp a srv/Shared.git/config",
                    "echo x > srv/Shared.git/hookſ/update", "mv srv/Shared.git srv/moved"):
        result = classify(command, cwd=home, allowed_roots=[home], home=home)
        assert GIT_PROTECTED_REASON in result.reasons, command
    for command in ("touch srv/Shared.git/refs/heads/x", "touch .git/worktrees/w/index",
                    "touch .git/modules/m/HEAD"):
        result = classify(command, cwd=home, allowed_roots=[home], home=home)
        assert GIT_PROTECTED_REASON not in result.reasons, command


def test_apfs_fold_matches_the_names_apfs_treats_as_equal() -> None:
    from agent_host.adapters.tools.shell.classifier import apfs_fold

    assert apfs_fold("alternateſ") == "alternates" and apfs_fold("HEAD.locK") == "head.lock"
    assert apfs_fold("ﬁle") == "file" and apfs_fold("Straße") == "strasse"
    assert apfs_fold(".gİt") != ".git" and apfs_fold(".gıt") != ".git"


def test_backend_agrees_with_the_differential_corpus() -> None:
    # The app's twin: GrantRulesFixtureTests.appAgreesWithTheDifferentialCorpus.
    from agent_host.adapters.tools.shell.classifier import git_dir_write_allowed
    from agent_host.adapters.tools.shell.command_text import command_text_problem

    corpus = json.loads((FIXTURES / "differential_corpus.json").read_text())
    for path, allowed in corpus["git_dir_write_allowed"]:
        assert git_dir_write_allowed(path) is allowed, path
    for text, ok in corpus["command_text_ok"]:
        assert (command_text_problem(text) is None) is ok, repr(text)


# --- Ruling 78g: submodule init/sync only when every .gitmodules URL is a network URL ------


def test_gitmodules_rule_matches_the_shared_fixture() -> None:
    from agent_host.adapters.tools.shell.command_parts import gitmodules_problem

    for case in _rules()["gitmodules"]["cases"]:
        assert (gitmodules_problem(case["text"]) is None) is case["ok"], case["text"]


def test_submodule_init_gets_a_grant_only_for_network_urls(repo) -> None:
    from agent_host.adapters.tools.shell.command_parts import git_config_run

    home, repo = repo
    config = str(repo / ".git" / "config")
    for command in ("git submodule init", "git submodule sync", "git submodule init lib"):
        assert not isinstance(git_config_run(command, [config]), str), command  # no .gitmodules
    (repo / ".gitmodules").write_text('[submodule "lib"]\n\tpath = lib\n\turl = ../lib.git\n')
    for command in ("git submodule init", "git submodule sync", "git submodule init lib"):
        assert isinstance(git_config_run(command, [config]), str), command
    (repo / ".gitmodules").write_text('[submodule "lib"]\n\tpath = lib\n\turl = https://e.com/lib.git\n')
    assert not isinstance(git_config_run("git submodule init", [config]), str)
    # A .gitmodules that is a symlink or a hard link to another file is never read.
    (repo / ".gitmodules").unlink()
    (repo / "other").write_text('[submodule "lib"]\n\turl = https://e.com/lib.git\n')
    (repo / ".gitmodules").symlink_to(repo / "other")
    assert isinstance(git_config_run("git submodule init", [config]), str)
    (repo / ".gitmodules").unlink()
    (repo / ".gitmodules").hardlink_to(repo / "other")
    assert isinstance(git_config_run("git submodule init", [config]), str)


# --- Ruling 76f, M1, M3: disconnects, cancels, request_permission --------------------------


def _silent(harness: Harness) -> None:
    """The app takes the run and never answers."""
    async def send_event(action, payload):
        harness.app.runs.append(payload)
        return True
    harness.app.send_event = send_event  # type: ignore[method-assign]


def _done_records(harness: Harness) -> list[dict]:
    return [d for _, d in harness.audit if d.get("phase") == "done"]


@pytest.mark.asyncio
async def test_disconnect_mid_run_reports_an_unknown_outcome(h: Harness) -> None:  # noqa: F811
    import asyncio

    from agent_host.adapters.tools.shell.session_client import DISCONNECTED_TEXT

    assert DISCONNECTED_TEXT == "The app disconnected; the command's outcome is unknown"
    _silent(h)
    task = asyncio.create_task(h.run("ls -la"))
    while not h.app.runs:
        await asyncio.sleep(0)
    h.client.forget_client("app-1")
    result = await task
    assert result["ok"] is False and DISCONNECTED_TEXT in result["error"]
    (done,) = _done_records(h)
    assert done["outcome"] == "disconnected"


@pytest.mark.asyncio
async def test_a_cancelled_run_gets_a_done_record(h: Harness) -> None:  # noqa: F811
    import asyncio

    _silent(h)
    task = asyncio.create_task(h.run("ls -la"))
    while not h.app.runs:
        await asyncio.sleep(0)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    (done,) = _done_records(h)
    assert done["outcome"] == "cancelled" and done["run_id"] == h.app.runs[0]["run_id"]
    assert [a for a, _ in h.app.controls] == ["stop"]


@pytest.mark.asyncio
async def test_done_records_carry_an_outcome(h: Harness) -> None:  # noqa: F811
    await h.run("ls -la")
    h.app.done = {"timed_out": True, "exit_code": None}
    await h.run("ls -la")
    assert [d["outcome"] for d in _done_records(h)] == ["completed", "timeout"]


def test_shell_request_permission_is_deferred_to_the_card(h: Harness) -> None:  # noqa: F811
    permission = h.plugin.permission_class({"resource": {"value": "rm notes.txt"}})
    assert permission.deferred is True and permission.required is True
    assert "own card" in permission.note
    read_only = h.plugin.permission_class({"resource": {"value": "ls"}})
    assert read_only.required is False


# --- Rulings 76e and 76g: network card text; timeouts report the signal -------------------


@pytest.mark.asyncio
async def test_network_card_says_its_servers_are_reachable(h: Harness) -> None:  # noqa: F811
    # Ruling 84b superseded 76e's "(incl. local servers)".
    await h.run("curl https://example.com")
    assert NETWORK_CARD_TEXT + " (curl)" in h.approver.requests[0].reasons


@pytest.mark.asyncio
async def test_timeout_results_report_the_signal(h: Harness) -> None:  # noqa: F811
    h.app.done = {"timed_out": True, "exit_code": None, "signal": 15}
    result = await h.run("ls -la")
    assert result["timed_out"] is True and result["signal"] == "SIGTERM"
    assert "SIGTERM" in result["summary"]
    h.app.done = {"timed_out": True, "exit_code": None, "signal": 9}
    assert (await h.run("ls -la"))["signal"] == "SIGKILL"


# --- Ruling 76b: git blame <path> is a card-less read --------------------------------------


def test_git_blame_of_a_path_is_a_card_less_hardened_read(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    root = tmp_path.resolve()
    _git("init", "-q", cwd=root)
    (root / "a.py").write_text("x\n")
    (root / "config").mkdir()
    (root / "config" / ".env").write_text("K=v\n")
    for command in ("git blame a.py", "git blame -L 1,5 a.py", "git blame -w -M -- a.py",
                    "git blame --date=short a.py"):
        r = classify(command, cwd=root, allowed_roots=[root], home=root)
        assert r.read_only and r.confident and r.refusal is None, (command, r.reasons)
        assert r.output_filter == "git_sensitive", command
        assert r.hardened_command and "core.hooksPath=/dev/null" in r.hardened_command, command
        assert r.hardened_command.endswith("-- a.py"), r.hardened_command
    for command in ("git blame config/.env", "git blame -S revs.txt a.py", "git blame HEAD a.py",
                    "git blame --contents x a.py", "git blame '*.py'", "git blame",
                    "git blame --ignore-revs-file f a.py", "git blame -L 'x' a.py"):
        r = classify(command, cwd=root, allowed_roots=[root], home=root)
        assert not (r.read_only and r.confident), command


# --- M6: card wording; tr/seq/sort/uniq/sed -n read-only -----------------------------------


def test_text_filters_are_card_less_reads_within_limits(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    root = tmp_path.resolve()
    (root / "f.txt").write_text("b\na\n")

    def card_free(command: str) -> bool:
        r = classify(command, cwd=root, allowed_roots=[root], home=root)
        return r.read_only and r.confident and r.refusal is None

    for command in ("tr a-z A-Z", "tr -d '\\r'", "seq 1 10", "seq -w 1 2 9", "sort f.txt",
                    "sort -rn -k2 -t, f.txt", "sort -u f.txt | uniq -c", "uniq f.txt",
                    "uniq -c -f 1 f.txt", "sed -n 1,20p f.txt", "sed -n '$p' f.txt",
                    "sed -n '/needle/p' f.txt", "sed -n 5p f.txt", "cat f.txt | sed -n 2p",
                    "ls | sort | uniq -c"):
        assert card_free(command), command
    for command in ("sort -o out.txt f.txt", "sort --output=out.txt f.txt", "sort --out out f.txt",
                    "sort -ro out f.txt", "sort -T /tmp f.txt", "sort --compress-program=gzip f.txt",
                    "sort --files0-from=list", "uniq f.txt out.txt", "sed -n 'w out' f.txt",
                    "sed -n '1p;w out' f.txt", "sed -i '' 1d f.txt", "sed 1,2p f.txt",
                    "sed -n '/x/e date' f.txt", "sed -n 1,2p ~/.ssh/id_rsa"):
        assert not card_free(command), command


def test_unknown_program_card_text_and_interactive_advice(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    root = tmp_path.resolve()
    r = classify("frobnicate --all", cwd=root, allowed_roots=[root], home=root)
    assert "runs a program the app doesn't recognise (frobnicate)" in r.reasons
    r = classify("less notes.txt", cwd=root, allowed_roots=[root], home=root)
    assert r.refusal and "files read" in r.refusal and "line range" in r.refusal


def test_git_blame_is_card_less_only_inside_roots_with_no_base_change(tmp_path) -> None:
    # Ruling 76b addendum.
    from agent_host.adapters.tools.shell.classifier import classify

    home = tmp_path.resolve()
    proj = home / "proj"
    (proj / "src").mkdir(parents=True)
    _git("init", "-q", cwd=proj)
    (proj / "src" / "main.py").write_text("x\n")
    (home / ".ssh").mkdir()
    (home / ".ssh" / "id_rsa").write_text("k")
    (home / "outside.py").write_text("x\n")

    def card_free(command: str) -> bool:
        r = classify(command, cwd=proj, allowed_roots=[proj], home=home)
        return r.read_only and r.confident and r.refusal is None

    assert card_free("git blame src/main.py")
    for command in ("git -C ~/.ssh blame id_rsa", "git blame ../.ssh/id_rsa", "git blame ../outside.py",
                    "git blame /etc/hosts", "git -C src blame main.py", "git -c x.y=z blame src/main.py",
                    "git --git-dir=.git blame src/main.py", "git --work-tree=. blame src/main.py",
                    "GIT_DIR=.git git blame src/main.py", "GIT_WORK_TREE=. git blame src/main.py"):
        assert not card_free(command), command


# --- Ruling 82e: elevated runs say exports and the venv don't carry ------------------------


@pytest.mark.asyncio
async def test_elevated_run_result_says_exports_and_venv_dont_carry(h: Harness) -> None:  # noqa: F811
    from agent_host.adapters.tools.shell.plugin import CLEAN_ENV_NOTE

    assert "source .venv/bin/activate &&" in CLEAN_ENV_NOTE and "FOO=1 cmd" in CLEAN_ENV_NOTE
    result = await h.run("curl https://example.com")
    assert CLEAN_ENV_NOTE in result["hint"]
    plain = await h.run("ls -la")
    assert CLEAN_ENV_NOTE not in plain.get("hint", "")


@pytest.mark.asyncio
async def test_card_hints_a_carried_variable_an_elevated_run_wont_have(h: Harness) -> None:  # noqa: F811
    h.app.done = {"carried": ["DATABASE_URL", "VIRTUAL_ENV", "bad name"]}
    await h.run("ls")                     # the app reports what the session carries
    await h.run("npm run migrate -- --url \"$DATABASE_URL\"")
    reasons = h.approver.requests[-1].reasons
    assert any("$DATABASE_URL" in r and "clean environment" in r for r in reasons), reasons
    assert any("virtualenv" in r for r in reasons), reasons
    await h.run("rm notes.txt")           # not elevated: exports apply, no hint
    assert not any("clean environment" in r for r in h.approver.requests[-1].reasons)


# --- Ruling 83e: iCloud Drive and file-provider folders are ordinary user folders ---------


def test_icloud_and_cloud_storage_are_not_protected_home(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import _Analysis, _Resolver

    home = tmp_path.resolve() / "home"
    home.mkdir()
    analyzer = _Analysis(home, [home / "proj"], home, _Resolver())
    cases = _rules()["home_protected"]
    for path in cases["protected"]:
        assert analyzer._is_protected_home(Path(path.replace("{home}", str(home)))), path
    for path in cases["allowed"]:
        assert not analyzer._is_protected_home(Path(path.replace("{home}", str(home)))), path


def test_a_write_into_icloud_drive_is_an_ordinary_outside_write(tmp_path) -> None:
    from agent_host.adapters.tools.shell.classifier import classify

    home = tmp_path.resolve() / "home"
    docs = home / "Library" / "Mobile Documents" / "com~apple~CloudDocs"
    docs.mkdir(parents=True)
    (home / "proj").mkdir()
    r = classify(f"cp notes.txt '{docs}/notes.txt'", cwd=home / "proj", allowed_roots=[home / "proj"],
                 home=home)
    assert r.refusal is None and r.outside_writes == (str(docs / "notes.txt"),), r
    agents = home / "Library" / "LaunchAgents"
    agents.mkdir(parents=True)
    r = classify(f"cp x.plist '{agents}/x.plist'", cwd=home / "proj", allowed_roots=[home / "proj"],
                 home=home)
    assert "writes a protected file" in " ".join(r.reasons) or r.refusal or r.outside_writes, r
