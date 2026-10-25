"""The backend ``shell`` tool (S4a): classification → approval → shell IPC → model result.

The LLM is an untrusted principal. These tests pin which commands may run without an
owner approval card, what the card says, what is sent to the app (``shell.run``), what the
model gets back and what the audit log records. The app is a fake at the IPC boundary;
the real shell engine is S3/S4b.
"""

from __future__ import annotations

import asyncio
import contextlib
import dataclasses
import hashlib
import json
import stat
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
from agent_host.adapters.tools.shell.classifier import CommandAssessment, classify
from agent_host.adapters.tools.shell.plugin import (
    CAP_SHELL,
    CAP_SUDO_TOUCH_ID,
    SUDO_SETUP_REASON,
    ShellPlugin,
)
from agent_host.adapters.tools.shell.redact import strip_controls
from agent_host.adapters.tools.shell.session_client import ShellSessionClient
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.contracts.types.domain import ExecutionMode
from agent_host.contracts.types.result import Success
from agent_host.contracts.types.tool_context import ShellToolContext

ADDR = "app-1"
KEY = b"k" * 32


# ---------------------------------------------------------------------------
# fakes
# ---------------------------------------------------------------------------


class FakeApp:
    """Answers every shell.run through the client's app-side handlers, like the S4b
    handler: the drawer stream (``shell.output`` chunks), then ``shell.done`` with
    ``output``, the app's one redaction pass over the raw output (Ruling 62h).

    ``output`` is what ``shell.done.output`` carries (a secret in it stands for a miss of
    the app's redaction). ``stream`` (default: the same text) is what the drawer chunks
    carry, split into reads of ``chunk`` characters (default: one read)."""

    def __init__(self, client: ShellSessionClient) -> None:
        self.client = client
        self.runs: list[dict[str, Any]] = []
        self.controls: list[tuple[str, dict[str, Any]]] = []
        self.output = "ok\n"
        self.stream: str | None = None
        self.chunk = 0
        self.done: dict[str, Any] = {}

    async def send_event(self, action: str, payload: dict[str, Any]) -> bool:
        assert action == "run"
        self.runs.append(payload)
        asyncio.get_running_loop().call_soon(self._answer, payload["run_id"])
        return True

    def _answer(self, run_id: str) -> None:
        stream = self.output if self.stream is None else self.stream
        size = self.chunk or max(1, len(stream))
        for seq, start in enumerate(range(0, len(stream), size), start=1):
            self.client.handle_output(
                ADDR, {"run_id": run_id, "text": stream[start:start + size], "seq": seq})
        # A compliant app (S4b) reports the PATH it ran with after every command.
        fields = dict(run_id=run_id, exit_code=0, duration_ms=5, cwd=self.client_cwd(),
                      timed_out=False, stopped=False, refused=None, truncated_bytes=0,
                      output=self.output, output_truncated_bytes=0,
                      path="/usr/bin:/bin:/usr/sbin:/sbin")
        fields.update(self.done)
        self.client.handle_done(ADDR, fields)

    def client_cwd(self) -> str:
        return self.runs[-1]["cwd"]

    async def send_control(self, action: str, payload: dict[str, Any]) -> bool:
        self.controls.append((action, payload))
        return True


class Approver:
    def __init__(self, *decisions: str) -> None:
        self.decisions = list(decisions) or ["once"]
        self.requests: list[ApprovalRequest] = []

    async def __call__(self, request: ApprovalRequest) -> str:
        self.requests.append(request)
        return self.decisions.pop(0) if len(self.decisions) > 1 else self.decisions[0]


@dataclasses.dataclass
class Harness:
    plugin: ShellPlugin
    client: ShellSessionClient
    app: FakeApp
    approver: Approver
    audit: list[tuple[str, dict[str, Any]]]
    store: ExactCommandAllowStore
    home: Path
    proj: Path
    outside: Path
    caps: set[str]
    mode: ExecutionMode = ExecutionMode.DIRECT

    def ctx(self, **overrides: Any) -> ShellToolContext:
        fields: dict[str, Any] = dict(
            request_id="req-1", session_id="chat-1", client_address=ADDR,
            execution_mode=self.mode, request_approval=self.approver,
            send_event=self.app.send_event, send_control=self.app.send_control,
            client_connected=lambda: True, client_capabilities=frozenset(self.caps),
            timeout_exempt=contextlib.nullcontext,
        )
        fields.update(overrides)
        return ShellToolContext(**fields)

    async def call(self, arguments: dict[str, Any], **ctx: Any) -> dict[str, Any]:
        result = await self.plugin.execute(arguments, ctx=self.ctx(**ctx))
        assert isinstance(result, Success)
        value = result.value
        json.dumps(value)  # the model response must be JSON-serialisable
        return value

    async def run(self, command: str, **extra: Any) -> dict[str, Any]:
        return await self.call({"action": "run", "command": command, **extra})


@pytest.fixture
def h(tmp_path: Path) -> Harness:
    home = (tmp_path / "home").resolve()
    proj = home / "proj"
    proj.mkdir(parents=True)
    (proj / "notes.txt").write_text("hello")
    outside = (tmp_path / "outside").resolve()
    outside.mkdir()
    client = ShellSessionClient(home=str(home), base_path="/usr/bin:/bin:/usr/sbin:/sbin",
                                hard_denied_writes=[str(tmp_path / "backend")],
                                allowed_roots=[str(home)], done_grace_s=1.0, stop_wait_s=0.2,
                                poll_s=0.01)
    store = ExactCommandAllowStore(tmp_path / "shell" / "allow.bin", KEY)
    audit: list[tuple[str, dict[str, Any]]] = []
    plugin = ShellPlugin()
    plugin.configure(client=client, allow_store=store, allowed_roots=[home], home=home,
                     audit=lambda event, data: audit.append((event, data)))
    harness = Harness(plugin=plugin, client=client, app=FakeApp(client), approver=Approver(),
                      audit=audit, store=store, home=home, proj=proj, outside=outside,
                      caps={CAP_SHELL, "shell.install_protection.v1"})
    client.session("chat-1", ADDR).cwd = str(proj)
    return harness


def _stub(**fields: Any) -> CommandAssessment:
    base: dict[str, Any] = dict(read_only=False, reasons=("stub",), network=False, sudo=False,
                                outside_writes=(), refusal=None, confident=True)
    base.update(fields)
    return CommandAssessment(**base)


@pytest.mark.asyncio
async def test_old_app_cannot_run_without_install_protection(h):
    h.caps = {CAP_SHELL}
    result = await h.run("pwd")
    assert result["ok"] is False
    assert "install protection" in result["output"].lower()
    assert not h.app.runs


# ---------------------------------------------------------------------------
# the plan's named tests
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_read_only_runs_without_card(h: Harness):
    result = await h.run("ls -la")
    assert h.approver.requests == []
    assert h.app.runs[0]["command"] == "ls -la"
    assert result["ok"] is True and result["exit_code"] == 0 and result["output"] == "ok\n"
    assert result["cwd"] == str(h.proj)
    assert set(result) >= {"exit_code", "duration_ms", "cwd", "output", "timed_out", "stopped"}


@pytest.mark.asyncio
async def test_structured_diagnostics_are_redacted_and_never_from_drawer(h: Harness):
    secret = "ghp_" + "aB0123456789" * 4
    h.app.output = f"example.py:2:3: error: rejected {secret}\n"
    h.app.stream = "drawer.py:99:1: error: drawer-only-secret\n"
    h.app.done = {"exit_code": 1}
    result = await h.run("mypy example.py")
    structured = result["structured"]
    assert structured["kind"] == "mypy"
    assert structured["errors"][0]["file"] == "example.py"
    assert "[REDACTED:" in structured["errors"][0]["message"]
    assert secret not in json.dumps(result)
    assert "drawer-only-secret" not in json.dumps(result)


@pytest.mark.asyncio
async def test_parser_receives_exact_final_model_text(h: Harness, monkeypatch):
    from agent_host.adapters.tools.shell import plugin

    seen = []
    monkeypatch.setattr(plugin, "parse_tool_output", lambda *args: seen.append(args))
    h.app.output = "boring line\n" * 10_000 + "x.c:1:1: error: missing symbol\n"
    h.app.done = {"exit_code": 1}
    result = await h.run("clang x.c")
    assert seen == [("clang x.c", result["output"], 1)]
    assert len(result["output"]) <= 30_000


@pytest.mark.asyncio
async def test_no_structured_result_for_missing_done_output(h: Harness):
    h.app.output = "test_example.py:1: error: not trustworthy\n"
    h.app.done = {"output": None, "exit_code": 1}
    result = await h.run("pytest")
    assert "structured" not in result


@pytest.mark.asyncio
async def test_risky_asks_once(h: Harness):
    await h.run("rm notes.txt")
    assert len(h.approver.requests) == 1
    card = h.approver.requests[0]
    assert card.tool == "shell" and card.title == "Run command"
    assert card.detail == "rm notes.txt"
    assert "deletes files" in card.reasons
    assert card.offers_always is True and card.requires_owner_auth is False
    assert h.app.runs[0]["command"] == "rm notes.txt"
    await h.run("rm notes.txt")  # "once" is not remembered
    assert len(h.approver.requests) == 2


@pytest.mark.asyncio
async def test_always_stores_exact(h: Harness):
    h.approver.decisions = ["always"]
    await h.run("rm notes.txt")
    assert h.store.list() == ["rm notes.txt"]
    await h.run("rm notes.txt \r\n")  # same command after ASCII-whitespace normalisation
    assert len(h.approver.requests) == 1
    await h.run("rm notes2.txt")  # a different command is never covered
    assert len(h.approver.requests) == 2
    decisions = [d["decision"] for e, d in h.audit if d.get("phase") == "decision"]
    assert decisions == ["always", "allow_store", "always"]


@pytest.mark.asyncio
async def test_sudo_requires_owner_auth_and_never_always(h: Harness):
    h.caps.add(CAP_SUDO_TOUCH_ID)
    await h.run("sudo ls /var/root")
    card = h.approver.requests[0]
    assert card.requires_owner_auth is True and card.offers_always is False
    assert card.risk == "high"
    assert card.detail == "sudo -k ls /var/root"  # the exact argv that runs
    sent = h.app.runs[0]
    assert sent["privileged"] is True
    assert sent["privileged_argv"] == ["sudo", "-k", "ls", "/var/root"]


@pytest.mark.asyncio
async def test_admin_card_discloses_the_install_protection_exception(h: Harness):
    """A-24: the owner sees the administrator scope before allowing the exact argv."""
    h.caps.add(CAP_SUDO_TOUCH_ID)
    h.approver.decisions = ["deny"]
    result = await h.run("sudo /usr/bin/printf 'admin marker'")

    assert result["ok"] is False
    assert h.app.runs == []
    card = h.approver.requests[0]
    assert card.title == "Run administrator command"
    assert card.detail == "sudo -k /usr/bin/printf 'admin marker'"
    assert card.reasons[0] == (
        "Runs as administrator outside the shell sandbox. Can change the agent's code, "
        "environment and stored data."
    )
    assert card.risk == "high" and card.requires_owner_auth
    assert not card.offers_always


@pytest.mark.asyncio
async def test_outside_write_requires_owner_auth_and_passes_paths(h: Harness):
    target = h.outside / "x.txt"
    await h.run(f"touch {target}")
    card = h.approver.requests[0]
    assert card.requires_owner_auth is True and card.offers_always is False
    assert any(str(target) in reason for reason in card.reasons)
    assert h.app.runs[0]["extra_write_paths"] == [str(target)]


@pytest.mark.asyncio
async def test_plan_mode_blocks_risky(h: Harness):
    h.mode = ExecutionMode.PLAN
    result = await h.run("rm notes.txt")
    assert result["ok"] is False and "Plan Mode" in result["output"]
    assert h.approver.requests == [] and h.app.runs == []
    ok = await h.run("ls")
    assert ok["ok"] is True and h.app.runs[0]["command"] == "ls"
    long = await h.run("ls", timeout_s=600)  # would need a card: not in Plan Mode
    assert long["ok"] is False and len(h.app.runs) == 1


@pytest.mark.asyncio
async def test_refusal_message(h: Harness):
    result = await h.run("vim notes.txt")
    assert result["ok"] is False
    assert "interactive terminal" in result["output"]
    assert result.get("refused")
    assert h.approver.requests == [] and h.app.runs == []
    blocked = await h.run("osascript -e 'tell app \"Finder\" to quit'")
    assert "computer use" in blocked["output"]


@pytest.mark.asyncio
async def test_output_redacted_and_capped_for_model(h: Harness):
    secret = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"
    h.app.output = "start " + secret + "\n" + ("x" * 120_000) + "\nend " + secret + "\n"
    result = await h.run("ls")
    assert secret not in result["output"]
    assert "[REDACTED:" in result["output"]
    assert len(result["output"]) <= 30_000
    assert result["output"].startswith("start ") and "end " in result["output"]


@pytest.mark.asyncio
async def test_audit_has_hash_not_text(h: Harness):
    command = "rm notes.txt"
    await h.run(command)
    digest = "sha256:" + hashlib.sha256(command.encode()).hexdigest()[:32]
    blob = json.dumps(h.audit)
    assert command not in blob and "notes.txt" not in blob
    assert "ok\\n" not in blob  # output never reaches the audit log
    decision = [d for e, d in h.audit if d.get("phase") == "decision"][0]
    assert decision["command_sha256"] == digest
    assert decision["decision"] == "once"
    assert decision["read_only"] is False and decision["network"] is False
    assert decision["sudo"] is False and decision["outside_writes"] == 0
    finished = [d for e, d in h.audit if d.get("phase") == "done"][0]
    assert finished["exit_code"] == 0 and finished["duration_ms"] == 5
    assert finished["command_sha256"] == digest
    # the decision is audited BEFORE the command is sent
    assert [e for e, d in h.audit][0] == "shell"


@pytest.mark.asyncio
async def test_session_end_sent(h: Harness):
    await h.run("ls")
    await h.client.end_session("chat-1")
    assert ("end", {"session_id": "chat-1"}) in h.app.controls


@pytest.mark.asyncio
async def test_sudo_refused_without_pam_tid(h: Harness):
    result = await h.run("sudo ls")
    assert result["ok"] is False
    assert SUDO_SETUP_REASON in result["output"]
    assert SUDO_SETUP_REASON == "Touch ID for sudo is not set up"  # the app's sheet trigger
    assert "pam_tid.so" in result["output"] and "/etc/pam.d/sudo_local" in result["output"]
    assert h.approver.requests == [] and h.app.runs == []


@pytest.mark.asyncio
async def test_every_sudo_cards_with_touch_id_and_k_flag(h: Harness):
    h.caps.add(CAP_SUDO_TOUCH_ID)
    h.approver.decisions = ["always"]  # even if an app answered "always"…
    await h.run("sudo ls")
    await h.run("sudo ls")
    assert len(h.approver.requests) == 2  # …every sudo run asks again
    assert all(r.requires_owner_auth and not r.offers_always for r in h.approver.requests)
    assert h.store.list() == []
    for sent in h.app.runs:
        assert sent["privileged_argv"][:2] == ["sudo", "-k"]


@pytest.mark.asyncio
async def test_allow_store_hit_never_skips_sudo_open_or_outside_write(h: Harness):
    h.caps.add(CAP_SUDO_TOUCH_ID)
    outside_cmd = f"touch {h.outside / 'y'}"
    for command in ("sudo ls", "open notes.txt", outside_cmd, "git init newrepo"):
        h.store.add(command)
    for command in ("sudo ls", "open notes.txt", outside_cmd, "git init newrepo"):
        await h.run(command)
    assert [r.detail for r in h.approver.requests] == [
        "sudo -k ls", "open notes.txt", outside_cmd, "git init newrepo",
    ]
    assert h.app.runs[1]["allow_open"] is True


@pytest.mark.asyncio
async def test_network_flag_only_when_approved_network(h: Harness):
    await h.run("curl https://example.com")
    await h.run("rm notes.txt")
    await h.run("ls")
    assert [r["allow_network"] for r in h.app.runs] == [True, False, False]
    h.approver.decisions = ["deny"]
    denied = await h.run("curl https://example.com")
    assert denied["ok"] is False and len(h.app.runs) == 3


# ---------------------------------------------------------------------------
# controller rulings
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_normalised_text_is_what_runs_and_what_the_card_shows(h: Harness):
    """Ruling 8: an approval of `rm notes.txt` can never run `rm notes.txt\\r`."""
    await h.run("  rm notes.txt\r\n")
    assert h.approver.requests[0].detail == "rm notes.txt"
    assert h.app.runs[0]["command"] == "rm notes.txt"


@pytest.mark.asyncio
async def test_offers_always_false_is_honoured(h: Harness):
    """Ruling 19: offers_always=False (e.g. unsafe git globals) is never an allow-store hit."""
    h.plugin.configure(classify_fn=lambda *a, **k: _stub(offers_always=False))
    h.store.add("git -c core.sshCommand=x fetch")
    await h.run("git -c core.sshCommand=x fetch")
    assert h.approver.requests[0].offers_always is False


@pytest.mark.asyncio
async def test_blocked_read_never_reuses_a_saved_exact_allow(h: Harness):
    command = f"cat '{h.home}/Library/Application Support/AIAgent/pairing-auth-token'"
    h.store.add(command)
    for _ in range(2):
        assert (await h.run(command))["ok"] is True
    assert len(h.approver.requests) == 2
    assert all(not card.offers_always for card in h.approver.requests)
    assert all("reads sensitive file" in card.reasons for card in h.approver.requests)


@pytest.mark.asyncio
async def test_unresolved_sensitive_read_never_reuses_saved_allow(h: Harness):
    command = 'cat "$HOME/Library/Application Support/AIAgent/pairing-auth-token"'
    h.store.add(command)
    h.approver.decisions = ["deny"]
    result = await h.run(command)
    assert result["ok"] is False
    assert len(h.approver.requests) == 1
    assert h.approver.requests[0].offers_always is False
    assert h.app.runs == []


@pytest.mark.asyncio
async def test_blocked_read_always_answer_is_only_one_run(h: Harness):
    command = f"cat '{h.home}/Library/Application Support/AIAgent/memory/reliability/ipc_outbox.jsonl'"
    h.approver.decisions = ["always"]
    await h.run(command)
    await h.run(command)
    assert len(h.approver.requests) == len(h.app.runs) == 2
    assert all(not card.offers_always for card in h.approver.requests)
    assert h.store.list() == []


@pytest.mark.asyncio
async def test_blocked_read_denial_never_dispatches_to_the_app(h: Harness):
    h.approver.decisions = ["deny"]
    result = await h.run(f"cat '{h.home}/Library/Application Support/AIAgent/memory/operation_journal.jsonl'")
    assert result["ok"] is False
    assert len(h.approver.requests) == 1
    assert h.app.runs == []


def test_permission_class_marks_blocked_read_as_deferred_risky(h: Harness):
    permission = h.plugin.permission_class({
        "resource": {"value": f"cat '{h.home}/Library/Application Support/AIAgent/pairing-auth-token'"},
        "session_id": "chat-1",
    })
    assert permission.required and permission.deferred
    assert permission.action_class == "risky"


@pytest.mark.asyncio
async def test_read_only_git_log_runs_hardened_with_overrides(h: Harness):
    """Rulings 37/53: the hardened form is executed with EVERY env override."""
    result = await h.run("git log -p")
    expected = classify("git log -p", cwd=h.proj, allowed_roots=[h.home], home=h.home)
    assert expected.hardened_command and expected.read_only
    sent = h.app.runs[0]
    assert sent["command"] == expected.hardened_command
    assert sent["env_overrides"] == expected.env_overrides
    assert sent["env_overrides"].get("GIT_NO_LAZY_FETCH") == "1"
    assert h.approver.requests == [] and result["ok"] is True


@pytest.mark.asyncio
async def test_every_env_override_key_is_applied(h: Harness):
    overrides = {"GIT_NO_LAZY_FETCH": "1", "GIT_LITERAL_PATHSPECS": "0", "EXTRA": "x"}
    h.plugin.configure(classify_fn=lambda *a, **k: _stub(
        read_only=True, reasons=(), hardened_command="git --no-pager log -- . ':!*.env'",
        env_overrides=overrides,
    ))
    await h.run("git log")
    assert h.app.runs[0]["command"] == "git --no-pager log -- . ':!*.env'"
    assert h.app.runs[0]["env_overrides"] == overrides


@pytest.mark.asyncio
async def test_compound_sudo_refused_with_split_message(h: Harness):
    """Ruling 47."""
    h.caps.add(CAP_SUDO_TOUCH_ID)
    result = await h.run("sudo ls; rm -rf ~")
    assert result["ok"] is False and "split" in result["output"].lower()
    assert h.approver.requests == [] and h.app.runs == []


@pytest.mark.asyncio
async def test_repo_creation_cards_with_dot_git_extra_write(h: Harness):
    """Rulings 48/57: git init/clone need an approved run re-allowing <dest>/.git."""
    # Ruling 77f: only one plain `git init <dir>` / `git clone <url> <dir>`, run as argv.
    await h.run("git init newrepo")
    card = h.approver.requests[0]
    assert card.requires_owner_auth is True and card.offers_always is False
    new = h.proj / "newrepo"
    assert h.app.runs[0]["extra_write_paths"] == [str(new), str(new / ".git")]
    assert h.app.runs[0]["git_argv"] == ["git", "init", str(new)]
    await h.run("git clone --depth 1 https://example.com/org/tool.git tool")
    assert h.app.runs[1]["extra_write_paths"] == [str(h.proj / "tool"), str(h.proj / "tool" / ".git")]
    assert h.app.runs[1]["git_argv"] == ["git", "clone", "--depth", "1",
                                         "https://example.com/org/tool.git", str(h.proj / "tool")]
    assert h.app.runs[1]["allow_network"] is True
    # Anything else creating a repository gets no grant, and says how to get one.
    for command in ("git init", "git init x && ln -s /tmp x/.git/hooks",
                    "git clone --upload-pack=evil https://e.com/r.git y",
                    "git clone ext::sh -c id z", "git -c core.hooksPath=/x init w",
                    "git init --template=evil v", "git clone --bare https://e.com/r.git u"):
        before = len(h.app.runs)
        await h.run(command)
        run = h.app.runs[before] if len(h.app.runs) > before else None
        assert run is None or (run["git_argv"] == [] and not any(
            p.endswith("/.git") for p in run["extra_write_paths"])), command


@pytest.mark.asyncio
async def test_unknown_repository_gets_an_ordinary_card_not_a_refusal(h: Harness):
    """Ruling 67 (N4): the sandbox keeps the protected git files blocked."""
    result = await h.run('cd "$DEST" && git init')
    card = h.approver.requests[0]
    assert card.requires_owner_auth is False
    assert any("can't tell which repository `git init` changes" in r for r in card.reasons)
    assert h.app.runs[0]["extra_write_paths"] == []
    assert result["ok"] is True


@pytest.mark.asyncio
async def test_program_from_writable_root_is_never_read_only(h: Harness):
    """Ruling 58: a carried PATH entry inside a writable root can't hijack `ls`."""
    fake_ls = h.proj / "bin" / "ls"
    fake_ls.parent.mkdir()
    fake_ls.write_text("#!/bin/sh\n")
    fake_ls.chmod(fake_ls.stat().st_mode | stat.S_IXUSR)
    h.client.session("chat-1", ADDR).path = f"{h.proj / 'bin'}:/usr/bin:/bin"
    await h.run("ls")
    card = h.approver.requests[0]
    assert any("runs a program from your folders" in r for r in card.reasons)
    assert card.offers_always is False


@pytest.mark.asyncio
async def test_unknown_session_path_is_conservative(h: Harness):
    h.client.session("chat-1", ADDR).path = None
    await h.run("ls")
    assert len(h.approver.requests) == 1


@pytest.mark.asyncio
async def test_long_timeout_needs_a_card(h: Harness):
    await h.run("ls", timeout_s=300)
    card = h.approver.requests[0]
    assert "runs up to 5 min" in card.reasons
    assert h.app.runs[0]["timeout_s"] == 300
    h.store.add("rm notes.txt")
    await h.run("rm notes.txt", timeout_s=900)  # an allow-store hit never covers a long run
    assert len(h.approver.requests) == 2


@pytest.mark.asyncio
async def test_git_output_filter_runs_before_redact_and_cap(h: Harness):
    """Ruling 59: filter → redact → cap, and the omitted count reaches the model."""
    calls: list[str] = []
    secret = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"

    def fake_filter(text: str) -> tuple[str, int]:
        calls.append(text)
        assert secret in text  # it saw the raw output, before redaction
        return text.replace("SENSITIVE-SECTION\n", ""), 2

    h.plugin.configure(
        classify_fn=lambda *a, **k: dataclasses.replace(
            _stub(read_only=True, reasons=(), hardened_command="git log -p"),
        ),
        output_filters={"git_sensitive": fake_filter},
    )
    # the stub has no output_filter field on this branch: emulate the S1 field
    original = h.plugin._assessment_filter
    h.plugin._assessment_filter = lambda a: "git_sensitive"  # type: ignore[method-assign]
    try:
        h.app.output = "SENSITIVE-SECTION\n" + secret + "\n" + "y" * 50_000
        result = await h.run("git log -p")
    finally:
        h.plugin._assessment_filter = original  # type: ignore[method-assign]
    assert calls and result["sensitive_sections_omitted"] == 2
    assert "SENSITIVE-SECTION" not in result["output"]
    assert secret not in result["output"] and len(result["output"]) <= 30_000


@pytest.mark.asyncio
async def test_unavailable_output_filter_withholds_output(h: Harness):
    h.plugin.configure(output_filters={})
    h.plugin._assessment_filter = lambda a: "git_sensitive"  # type: ignore[method-assign]
    h.app.output = "secret history\n"
    result = await h.run("git log -p")
    assert "secret history" not in result["output"]
    assert "withheld" in result["output"]


def test_output_filter_is_read_from_the_assessment_defensively():
    plugin = ShellPlugin()
    assert plugin._assessment_filter(_stub()) is None

    @dataclasses.dataclass(frozen=True)
    class WithFilter:
        output_filter: str | None = "git_sensitive"

    assert plugin._assessment_filter(WithFilter()) == "git_sensitive"


# ---------------------------------------------------------------------------
# more behaviour
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_denied_runs_nothing_and_tells_the_model(h: Harness):
    h.approver.decisions = ["deny"]
    result = await h.run("rm notes.txt")
    assert result["ok"] is False and "denied" in result["output"].lower()
    assert h.app.runs == []
    assert [d["decision"] for e, d in h.audit if d.get("phase") == "decision"] == ["deny"]


@pytest.mark.asyncio
async def test_no_approver_fails_closed(h: Harness):
    result = await h.call({"action": "run", "command": "rm notes.txt"}, request_approval=None)
    assert result["ok"] is False and h.app.runs == []


@pytest.mark.asyncio
async def test_app_without_shell_engine_is_told(h: Harness):
    h.caps.clear()
    result = await h.run("ls")
    assert result["ok"] is False and "update" in result["output"].lower()
    assert h.app.runs == []


@pytest.mark.asyncio
async def test_bad_arguments(h: Harness):
    assert (await h.call({"action": "run"}))["ok"] is False
    assert (await h.call({"action": "run", "command": " \r\n "}))["ok"] is False
    assert (await h.call({"action": "run", "command": "ls", "timeout_s": 0}))["ok"] is False
    assert (await h.call({"action": "run", "command": "ls", "timeout_s": 1801}))["ok"] is False
    assert (await h.call({"action": "run", "command": "ls", "timeout_s": True}))["ok"] is False
    assert (await h.call({"action": "explode"}))["ok"] is False
    assert (await h.call({"action": "stop"}))["ok"] is False
    assert h.app.runs == []


@pytest.mark.asyncio
async def test_nonzero_exit_is_not_ok_but_reported(h: Harness):
    h.app.done = {"exit_code": 2}
    result = await h.run("ls missing")
    assert result["ok"] is False and result["exit_code"] == 2
    assert result["summary"].startswith("Exit 2")


@pytest.mark.asyncio
async def test_card_preview_summary_never_carries_output(h: Harness):
    h.app.output = "Touch ID for sudo is not set up\n"
    result = await h.run("ls")
    assert "Touch ID" not in result["summary"]
    assert result["summary"].startswith("Exit 0")


@pytest.mark.asyncio
async def test_app_refusal_and_truncation_reach_the_model(h: Harness):
    h.app.done = {"exit_code": None, "refused": "Interactive prompt detected",
                  "truncated_bytes": 1234, "hint": "macOS privacy protection…"}
    result = await h.run("ls")
    assert result["ok"] is False
    assert result["refused"] == "Interactive prompt detected"
    assert result["truncated_bytes"] == 1234 and result["hint"].startswith("macOS")


@pytest.mark.asyncio
async def test_background_job_lifecycle(h: Harness):
    h.app.done = {"exit_code": None, "background_pid": 99, "log_path": "/tmp/job.log"}
    started = await h.run("python3 -m http.server", background=True)
    assert started["ok"] is True and started["background"] is True
    job_id = started["job_id"]
    assert h.app.runs[0]["background"] is True
    assert "background" in " ".join(h.approver.requests[0].reasons)
    jobs = await h.call({"action": "jobs"})
    assert jobs["ok"] is True and jobs["jobs"][0]["job_id"] == job_id
    stopped = await h.call({"action": "stop", "job_id": job_id})
    assert stopped["ok"] is True
    assert h.app.controls[-1] == ("stop", {"run_id": job_id, "session_id": "chat-1"})
    unknown = await h.call({"action": "stop", "job_id": "shell-nope"})
    assert unknown["ok"] is False


@pytest.mark.asyncio
async def test_approved_runs_are_exempt_from_the_prompt_clock(h: Harness):
    entered: list[str] = []

    @contextlib.contextmanager
    def exempt():
        entered.append("x")
        yield

    await h.call({"action": "run", "command": "rm notes.txt"}, timeout_exempt=exempt)
    assert len(entered) == 2  # the owner's thinking time and the approved run
    entered.clear()
    await h.call({"action": "run", "command": "ls"}, timeout_exempt=exempt)
    assert entered == []  # card-less runs count toward the prompt timeout


@pytest.mark.asyncio
async def test_runs_in_one_session_are_serialised(h: Harness):
    order: list[str] = []
    original = h.app._answer

    def slow_answer(run_id: str) -> None:
        order.append(run_id)
        asyncio.get_running_loop().call_later(0.05, original, run_id)

    h.app._answer = slow_answer  # type: ignore[method-assign]
    await asyncio.gather(h.run("ls"), h.run("pwd"))
    assert len(order) == 2 and len(h.app.runs) == 2


def test_permission_class_read_only_skips_and_risky_requires(h: Harness):
    def rp(command: str) -> dict[str, Any]:
        return {"tool": "shell", "action": "Run", "resource": {"kind": "composite",
                                                               "value": command}}

    ro = h.plugin.permission_class(rp("ls -la"))
    assert ro.action_class == "read_only" and ro.required is False
    risky = h.plugin.permission_class(rp("rm -rf notes.txt"))
    assert risky.action_class == "risky" and risky.required is True
    assert h.plugin.permission_class({"tool": "shell"}).required is True


def test_unconfigured_plugin_fails_closed():
    plugin = ShellPlugin()
    assert plugin.name == "shell"
    assert plugin.health_check().is_err


# ---------------------------------------------------------------------------
# Fix round 1
# ---------------------------------------------------------------------------


@pytest.mark.asyncio
async def test_background_runs_always_card_and_are_never_allowlisted(h: Harness):
    """I1: a background job has no time limit, so it never runs card-free."""
    await h.run("cat /dev/zero", background=True)  # read-only, but unlimited
    card = h.approver.requests[0]
    assert card.offers_always is False
    assert any("background" in r for r in card.reasons)
    h.store.add("tail -f notes.txt")  # e.g. an "Always" from a short foreground run
    await h.run("tail -f notes.txt", background=True)
    assert len(h.approver.requests) == 2
    h.approver.decisions = ["always"]
    await h.run("sleep 1000", background=True)
    assert "sleep 1000" not in h.store.list()


@pytest.mark.asyncio
async def test_plan_mode_blocks_background_runs(h: Harness):
    h.mode = ExecutionMode.PLAN
    result = await h.run("tail -f notes.txt", background=True)
    assert result["ok"] is False and "Plan Mode" in result["output"]
    assert h.app.runs == [] and h.approver.requests == []


@pytest.mark.asyncio
async def test_decision_audit_failure_refuses_to_run(h: Harness):
    """I2: audit-before-act fails closed."""
    def broken(event: str, data: dict[str, Any]) -> None:
        raise OSError("disk full")

    h.plugin.configure(audit=broken)
    h.caps.add(CAP_SUDO_TOUCH_ID)
    for command in ("ls", "sudo ls", f"touch {h.outside / 'z'}"):
        result = await h.run(command)
        assert result["ok"] is False and "audit" in result["output"].lower()
    assert h.app.runs == []


@pytest.mark.asyncio
async def test_done_audit_failure_still_returns_the_result(h: Harness):
    def done_fails(event: str, data: dict[str, Any]) -> None:
        if data.get("phase") == "done":
            raise OSError("disk full")
        h.audit.append((event, data))

    h.plugin.configure(audit=done_fails)
    result = await h.run("ls")
    assert result["ok"] is True and len(h.app.runs) == 1


@pytest.mark.asyncio
async def test_git_remote_add_cards_with_touch_id_and_config_path(h: Harness):
    """I3 / Ruling 60."""
    (h.proj / ".git").mkdir()
    await h.run("git remote add origin https://example.com/x.git")
    card = h.approver.requests[0]
    assert card.requires_owner_auth is True and card.offers_always is False
    assert any("git configuration" in r for r in card.reasons)
    assert h.app.runs[0]["extra_write_paths"] == [str(h.proj / ".git" / "config")]
    h.store.add("git config user.name Me")
    await h.run("git config user.name Me")
    assert len(h.approver.requests) == 2  # never allow-listed


@pytest.mark.asyncio
async def test_app_strings_are_redacted_before_the_model(h: Harness):
    """M1."""
    token = "ghp_" + "a" * 36
    h.app.done = {"exit_code": None, "hint": "see " + token,
                  "refused": "prompt: sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-x"}
    result = await h.run("ls")
    assert token not in result["hint"] and "[REDACTED:" in result["hint"]
    assert "FaKe0123456789" not in result["refused"]
    assert "FaKe0123456789" not in result["summary"]


@pytest.mark.asyncio
async def test_open_reason_and_never_card_free(h: Harness):
    """M4: `open` behind a wrapper still gets LaunchServices, a stated reason and a card."""
    await h.run("nice open notes.txt")  # (nohup is refused: Ruling 82b)
    card = h.approver.requests[0]
    assert h.app.runs[0]["allow_open"] is True
    assert any("opens apps or files" in r for r in card.reasons)
    h.plugin.configure(classify_fn=lambda *a, **k: _stub(read_only=True, reasons=()))
    await h.run("open notes.txt")
    assert len(h.approver.requests) == 2  # even a (wrongly) read-only open is carded


@pytest.mark.asyncio
async def test_env_u_open_is_not_an_open(h: Harness):
    await h.run("env -u open ls")
    assert h.app.runs[-1]["allow_open"] is False


def test_permission_class_uses_the_sessions_cwd(h: Harness):
    """M6: classification happens where the chat's shell actually is."""
    request: dict[str, Any] = {
        "tool": "shell", "resource": {"kind": "composite", "value": "grep -r SECRET ."}}
    session = h.client.session("chat-1", ADDR)
    session.cwd = str(h.proj)  # no secrets below proj
    assert h.plugin.permission_class(request).required is True  # no session: home (~/.ssh…)
    request["session_id"] = "chat-1"
    assert h.plugin.permission_class(request).required is False  # searched in proj
    (h.outside / ".env").write_text("SECRET=1")
    session.cwd = str(h.outside)
    assert h.plugin.permission_class(request).required is True  # searched next to a .env
    assert h.client.existing_session("unknown") is None
    request["session_id"] = "unknown"
    assert h.plugin.permission_class(request).required is True
    assert h.client.existing_session("unknown") is None  # a lookup never creates state


@pytest.mark.asyncio
async def test_planning_filesystem_lookups_run_off_the_event_loop(h: Harness, monkeypatch):
    import threading

    from agent_host.adapters.tools.shell import plugin as plugin_module

    seen: list[str] = []
    original = plugin_module.repo_creation_writes

    def spy(*args: Any, **kwargs: Any):
        seen.append(threading.current_thread().name)
        return original(*args, **kwargs)

    monkeypatch.setattr(plugin_module, "repo_creation_writes", spy)
    await h.run("ls")
    assert seen and seen[0] != threading.main_thread().name


@pytest.mark.asyncio
async def test_no_engine_and_classifier_errors_are_audited_by_hash(h: Harness):
    """M7."""
    h.caps.clear()
    await h.run("rm notes.txt")
    h.caps.add(CAP_SHELL)
    h.caps.add("shell.install_protection.v1")

    def boom(*a: Any, **k: Any) -> CommandAssessment:
        raise RuntimeError("classifier exploded")

    h.plugin.configure(classify_fn=boom)
    result = await h.run("rm notes.txt")
    assert result["ok"] is False
    decisions = [d for e, d in h.audit if d.get("phase") == "decision"]
    assert [d["decision"] for d in decisions] == ["no_engine", "classifier_error"]
    digest = "sha256:" + hashlib.sha256(b"rm notes.txt").hexdigest()[:32]
    assert all(d["command_sha256"] == digest for d in decisions)
    assert "notes.txt" not in json.dumps(h.audit)


@pytest.mark.asyncio
async def test_card_lists_at_most_a_dozen_paths(h: Harness):
    """M9: a hostile .gitmodules can't flood the approval card."""
    (h.proj / ".git").mkdir()
    (h.proj / ".gitmodules").write_text("".join(
        f'[submodule "m{i}"]\n\tpath = mods/m{i}\n' for i in range(50)))
    await h.run("git submodule update --init")
    card = h.approver.requests[0]
    # Rulings 77f/77h: `submodule update` is not a table-allowed config writer, so it gets no
    # grant at all (and never a submodule's .git); the card says how to get one.
    assert any("can't get a grant" in r for r in card.reasons)
    assert h.app.runs[0]["extra_write_paths"] == [] and h.app.runs[0]["git_argv"] == []


@pytest.mark.asyncio
async def test_push_set_upstream_cards_with_config_path_and_network(h: Harness):
    """Ruling 60b: `git push -u` records the upstream in .git/config (Ruling 78f extension:
    only for a remote the repository already configures)."""
    (h.proj / ".git").mkdir()
    (h.proj / ".git" / "config").write_text('[remote "origin"]\n\turl = https://e.com/r.git\n')
    await h.run("git push -u origin topic")
    card = h.approver.requests[0]
    assert card.requires_owner_auth is True and card.offers_always is False
    assert h.app.runs[0]["extra_write_paths"] == [str(h.proj / ".git" / "config")]
    assert h.app.runs[0]["allow_network"] is True
    await h.run("git push origin topic")  # no upstream: no config write, no Touch ID
    assert h.approver.requests[1].requires_owner_auth is False
    assert h.app.runs[1]["extra_write_paths"] == []


# ---------------------------------------------------------------------------
# Ruling 62h: the model's text is shell.done.output, never the drawer stream
# ---------------------------------------------------------------------------

_OPENAI = "sk-proj-" + "V52D1pjFnf0mwM4dwrAjQx7Lk9" * 2
_ANTHROPIC = "sk-ant-api03-" + "FaKe0123456789abcdefXYZ" * 4 + "-FaKe012345"
_PEM_BODY = [
    "Proc-Type: 4,ENCRYPTED",
    "DEK-Info: AES-128-CBC,8D1E2F3A4B5C6D7E8F9A0B1C2D3E4F50",
    "",
    "MIIEpAIBAAKCAQEAuF4kQ2k6c9cX1mY0b7oQwZ8e3n2r5t1y9u8i7o6p5a4s3d2f",
    "1g0h9j8k7l6z5x4c3v2b1n0mQWERTYUIOPASDFGHJKLZXCVBNM1234567890abcd",
]
_ESC = "\x1b"


@pytest.mark.asyncio
async def test_stream_leaks_never_reach_the_model_when_done_output_is_clean(h: Harness):
    """The drawer stream missed secrets in every way review C measured (a raw remainder
    after a mask, encrypted-PEM body lines, a raw prefix split over reads); the app's
    one pass over the raw output is correct. The model sees only the clean text."""
    leaky_stream = (
        "env:\nOPENAI_API_KEY=[REDACTED:openai_api_key]" + _OPENAI[12:] + "\n"
        "-----BEGIN RSA PRIVATE KEY-----\n" + "\n".join(_PEM_BODY) + "\n"
        "-----END RSA PRIVATE KEY-----\n"
        "token " + _ANTHROPIC + "\n"
    )
    clean = ("env:\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n"
             "[REDACTED:private_key_block]\ntoken [REDACTED:anthropic_api_key]\n")
    h.app.stream, h.app.chunk, h.app.output = leaky_stream, 7, clean
    result = await h.run("cat .env key.pem")
    assert result["ok"] is True and result["output"] == clean
    for leaked in (_OPENAI[12:], _ANTHROPIC, *[line for line in _PEM_BODY if line]):
        assert leaked not in result["output"]
    blob = json.dumps(h.audit)
    assert _OPENAI[12:] not in blob and "token" not in blob  # no output in the audit
    done = [d for e, d in h.audit if d.get("phase") == "done"][-1]
    assert done["output_returned"] is True and done["output_chars"] == len(clean)


@pytest.mark.asyncio
@pytest.mark.parametrize("missing", ["absent", None, 42, ["chunk"]])
async def test_no_done_output_fails_closed_with_the_exit_status(h: Harness, missing: Any):
    h.app.stream = "visible in the drawer " + _ANTHROPIC + "\n"
    h.app.done = {"exit_code": 3}
    if missing == "absent":
        h.app.output = ""
        original = h.app._answer

        def answer_without_output(run_id: str) -> None:
            h.client.handle_output(ADDR, {"run_id": run_id, "text": h.app.stream, "seq": 1})
            h.client.handle_done(ADDR, {"run_id": run_id, "exit_code": 3, "duration_ms": 5,
                                        "cwd": h.app.client_cwd(), "timed_out": False,
                                        "stopped": False, "refused": None,
                                        "truncated_bytes": 0, "path": "/usr/bin:/bin"})

        h.app._answer = answer_without_output  # type: ignore[method-assign]
    else:
        h.app.done["output"] = missing
    try:
        result = await h.run("ls")
    finally:
        if missing == "absent":
            h.app._answer = original  # type: ignore[method-assign]
    assert result["output"] == ("The app didn't return this command's output. "
                                "Exit status: 3.")
    assert result["exit_code"] == 3 and result["ok"] is False
    assert "drawer" not in json.dumps(result) and _ANTHROPIC not in json.dumps(result)
    done = [d for e, d in h.audit if d.get("phase") == "done"][-1]
    assert done["output_returned"] is False and done["output_chars"] == 0


@pytest.mark.asyncio
async def test_no_done_at_all_fails_closed_without_the_stream(h: Harness):
    async def stream_only(action: str, payload: dict[str, Any]) -> bool:
        h.app.runs.append(payload)
        h.client.handle_output(ADDR, {"run_id": payload["run_id"],
                                      "text": "partial " + _OPENAI, "seq": 1})
        return True  # and never a shell.done

    result = await h.call({"action": "run", "command": "ls", "timeout_s": 1},
                          send_event=stream_only)
    assert result["timed_out"] is True and result["exit_code"] is None
    assert result["output"] == ("The app didn't return this command's output. "
                                "Exit status: none.")
    assert "partial" not in json.dumps(result)


@pytest.mark.asyncio
async def test_done_output_with_escapes_around_secrets_is_masked(h: Harness):
    """A redaction miss in the app (an escape before or inside the token): the
    backend's strip + redact still masks it."""
    h.app.stream = "drawer only\n"
    h.app.output = (
        f"a {_ESC}(B{_ANTHROPIC}\n"
        f"b {_ESC}7{_OPENAI}{_ESC}8\n"
        f"c {_ANTHROPIC[:25]}{_ESC}]0;title\x07{_ANTHROPIC[25:]}\n"
        f"d {_ESC}]0;title{_OPENAI}\n"
        f"e {_ANTHROPIC[:40]}{_ESC}[31m{_ANTHROPIC[40:]}{_ESC}[m\n"
    )
    result = await h.run("printenv")
    out = result["output"]
    assert _ESC not in out and "\x07" not in out
    for secret in (_ANTHROPIC, _OPENAI):
        for i in range(0, len(secret) - 12):
            assert secret[i:i + 12] not in out, (secret[:10], i)
    rows = out.split("\n")
    assert len(rows) == 6 and rows[-1] == ""
    # Each line is masked in place, or whole when the escape touched the secret (62i).
    for row in rows[:-1]:
        assert "[REDACTED:" in row or row == "[control sequence removed]", row
    assert rows[0] == "a [REDACTED:anthropic_api_key]"


@pytest.mark.asyncio
async def test_coloured_output_reaches_the_model_cleanly(h: Harness):
    h.app.output = (f"{_ESC}[1;34msrc{_ESC}[0m  {_ESC}[1;32mbuild.sh{_ESC}[0m  README.md\r\n"
                    f"Downloading 10%\rDownloading 100%\r\n{_ESC}(B{_ESC}[mdone\n")
    result = await h.run("ls --color=always")
    assert result["output"] == "src  build.sh  README.md\nDownloading 100%\ndone\n"


@pytest.mark.asyncio
@pytest.mark.parametrize("size", [29_999, 30_001, 199_999, 200_000, 400_000, 400_001,
                                  1_048_576])
async def test_large_done_output_near_the_caps(h: Harness, size: int):
    head = "first " + _ANTHROPIC + "\n"
    tail = "last " + _OPENAI + "\n"
    filler_len = size - len(head) - len(tail)
    filler = (f"{_ESC}[32mok{_ESC}[0m line\n" * (filler_len // 20 + 1))[:filler_len]
    h.app.output = head + filler + tail
    h.app.stream = "drawer\n"
    h.app.done = {"output_truncated_bytes": 7_340 if size > 1_000_000 else 0,
                  "truncated_bytes": 7_340 if size > 1_000_000 else 0}
    result = await h.run("cat big.log")
    out = result["output"]
    assert len(out) <= 30_000
    assert out.startswith("first [REDACTED:anthropic_api_key]\n")
    assert out.endswith("last [REDACTED:openai_api_key]\n")
    assert _ANTHROPIC not in out and _OPENAI not in out and _ESC not in out
    if len(strip_controls(h.app.output)) > 30_000:  # the model cap counts stripped text
        assert " omitted] …" in out
    if size > 1_000_000:
        assert result["output_truncated_bytes"] == 7_340
    else:
        assert "output_truncated_bytes" not in result


@pytest.mark.asyncio
async def test_model_keeps_diagnostics_after_the_old_backend_bound(h: Harness):
    h.app.output = "building ordinary object\n" * 30_000
    h.app.output += "src/critical.c:17:3: error: buried failure\n"
    h.app.output += "building ordinary object\n" * 30_000
    h.app.stream = "drawer is not the source\n"
    result = await h.run("cat build.log")
    assert "src/critical.c:17:3: error: buried failure" in result["output"]
    assert len(result["output"]) <= 30_000
    assert "drawer is not the source" not in result["output"]


@pytest.mark.asyncio
@pytest.mark.parametrize("gaps", [True, None, "false", 0, 1, []])
async def test_git_section_filter_withholds_noncontiguous_wire_output(h: Harness, gaps):
    # An omitted diff header must never make a sensitive body look like ordinary text.
    h.app.output = "… [lines 41–900 omitted] …\n+private medical history\n"
    h.app.done = {"output_has_gaps": gaps}
    result = await h.run("git diff")
    assert "private medical history" not in result["output"]
    assert "withheld" in result["output"].lower()


@pytest.mark.asyncio
async def test_large_contiguous_git_output_is_filtered_before_selection(h: Harness):
    h.app.output = ('diff --git a/ordinary.txt b/ordinary.txt\n' + '+ordinary\n' * 60_000
                    + 'diff --git a/.env b/.env\n+PRIVATE_UNPATTERNED_VALUE\n')
    h.app.done = {"output_has_gaps": False}
    result = await h.run("git diff")
    assert "PRIVATE_UNPATTERNED_VALUE" not in result["output"]
    assert result["sensitive_sections_omitted"] == 1


@pytest.mark.asyncio
async def test_git_filter_gets_done_output_and_the_model_text_is_stripped(h: Harness):
    """The filter gets shell.done.output (it reads past colour codes itself); redact,
    which strips control sequences first, runs on what it keeps (Rulings 59, 62h/62i)."""
    seen: list[str] = []

    def fake_filter(text: str) -> tuple[str, int]:
        seen.append(text)
        return text, 0

    h.plugin.configure(output_filters={"git_sensitive": fake_filter})
    h.plugin._assessment_filter = lambda a: "git_sensitive"  # type: ignore[method-assign]
    h.app.output = f"{_ESC}[1mdiff --git a/x b/x{_ESC}[m\n+new\r\n"
    h.app.stream = "stream text\n"
    result = await h.run("git diff")
    assert seen == [h.app.output]
    assert result["output"] == "diff --git a/x b/x\n+new\n"


@pytest.mark.asyncio
async def test_done_output_cr_overwrites_and_long_osc_never_reveal_secrets(h: Harness):
    """Ruling 62i through the plugin: a header overwritten by \\r still anchors its value,
    a token cut by \\r is masked whole, and an OSC over the bound drops its line."""
    h.app.output = (
        "Authorization: Bearer \rabcdefghijklmnopqrstuvwxyz0123\n"
        f"key {_ANTHROPIC[:30]}\r{_ANTHROPIC[30:]}\n"
        f"x {_ESC}]0;{'A' * 3_000}{_OPENAI}\nlast line\n"
    )
    result = await h.run("cat log")
    out = result["output"]
    for secret in ("abcdefghijklmnopqrstuvwxyz0123", _ANTHROPIC, _OPENAI):
        assert not [secret[i:i + 8] for i in range(len(secret) - 7) if secret[i:i + 8] in out]
    assert out.endswith("[control sequence removed]\nlast line\n")


def test_schema_description_says_when_exported_variables_carry_over():
    """Only commands with no network, outside writes or `open` keep exported variables, and
    the model must set variables inside any other command (the description once said all
    exports carried over)."""
    schema = json.loads(
        (Path(__file__).resolve().parents[2] / "schemas" / "shell.json").read_text("utf-8")
    )
    description = schema["description"]
    assert (
        "Exported variables carry over to the next command, except that commands needing "
        "network, outside writes or `open` start from a clean environment (set variables "
        "inside the command, e.g. `source .venv/bin/activate && pip install …`)."
    ) in description
    assert "`cd` and exported variables carry over" not in description

# Host-scoped egress has no silent whole-network fallback when explicitly enabled.
@pytest.fixture
def scoped_proxies(monkeypatch):
    from agent_host.adapters.tools.shell.egress_proxy import EgressProxy
    monkeypatch.setenv("AI_AGENT_SHELL_HOST_SCOPED_NETWORK", "1")
    handles = []
    original = EgressProxy.start

    async def start(self, hosts, *, run_id):
        handle = await original(self, hosts, run_id=run_id)
        handles.append((hosts, handle))
        return handle

    monkeypatch.setattr(EgressProxy, "start", start)
    return handles


@pytest.mark.asyncio
async def test_scoped_flag_off_preserves_existing_wire_and_card(h, scoped_proxies, monkeypatch):
    monkeypatch.delenv("AI_AGENT_SHELL_HOST_SCOPED_NETWORK")
    assert (await h.run("curl https://example.com"))["ok"]
    assert not scoped_proxies
    assert "network_proxy_port" not in h.app.runs[0]
    assert "other devices" in str(h.approver.requests)


@pytest.mark.asyncio
async def test_scoped_network_card_hosts_wire_binding_lifetime_and_audit(h, scoped_proxies):
    assert (await h.run("pip download example"))["ok"]
    assert len(scoped_proxies) == 1
    hosts, handle = scoped_proxies[0]
    assert hosts == frozenset({"pypi.org", "files.pythonhosted.org"})
    card = str(h.approver.requests)
    assert all(host in card for host in hosts)
    assert "other devices" not in card
    assert h.app.runs[0]["network_proxy_port"] == handle.port
    assert h.app.runs[0]["env_overrides"] == handle.env()
    assert handle.closed and not handle._proxy._tasks
    assert handle.url not in str(h.audit) and "aia-proxy-" not in str(h.audit)


@pytest.mark.asyncio
@pytest.mark.parametrize("command", ["ssh example.com", "git fetch", "curl $TARGET"])
async def test_scoped_unknown_hosts_fail_closed_before_card(h, scoped_proxies, command):
    result = await h.run(command)
    assert not result["ok"]
    assert "host" in result["summary"].lower()
    assert not h.app.runs and not h.approver.requests and not scoped_proxies


@pytest.mark.asyncio
async def test_scoped_deny_does_not_start_proxy(h, scoped_proxies):
    h.approver.decisions = ["deny"]
    assert not (await h.run("curl https://example.com"))["ok"]
    assert not scoped_proxies and not h.app.runs


@pytest.mark.asyncio
async def test_scoped_proxy_start_failure_has_no_broad_retry(h, monkeypatch):
    from agent_host.adapters.tools.shell.egress_proxy import EgressProxy
    monkeypatch.setenv("AI_AGENT_SHELL_HOST_SCOPED_NETWORK", "1")

    async def fail(*args, **kwargs):
        raise OSError("listener unavailable")

    monkeypatch.setattr(EgressProxy, "start", fail)
    result = await h.run("curl https://example.com")
    assert not result["ok"] and "proxy" in result["summary"]
    assert not h.app.runs


@pytest.mark.asyncio
@pytest.mark.parametrize("end", ["stop", "app_stop", "end", "disconnect", "takeover", "exited", "missing"])
async def test_scoped_background_proxy_owned_until_job_or_session_ends(h, scoped_proxies, end):
    h.app.done.update(background_pid=123, log_path=str(h.home / "job.log"))
    result = await h.run("curl https://example.com", background=True)
    assert result["ok"]
    _, handle = scoped_proxies[0]
    session = h.client.existing_session("chat-1")
    assert not handle.closed
    if end == "stop":
        await h.client.stop_job(session, handle.run_id, h.app.send_control)
    elif end == "app_stop":
        assert h.client.handle_app_stop(ADDR, {"run_id": handle.run_id})
    elif end == "end":
        await h.client.end_session("chat-1")
    elif end == "disconnect":
        h.client.forget_client(ADDR)
    elif end == "takeover":
        h.client.session("chat-1", "new-app")
    else:
        jobs = [{"run_id": handle.run_id, "running": False, "exit_code": 0}] if end == "exited" else []
        assert h.client.handle_jobs(ADDR, {"session_id": "chat-1", "jobs": jobs})
    assert handle.closed  # synchronous revocation, before asynchronous drain
    await asyncio.gather(*h.client._tasks)
    assert not handle._proxy._tasks


@pytest.mark.asyncio
@pytest.mark.parametrize("mode", ["cancel", "send_failed", "quick_exit"])
async def test_scoped_proxy_cleanup_when_run_never_becomes_live_job(h, scoped_proxies, mode):
    if mode == "quick_exit":
        h.app.done.update(background_pid=123, background_exited=True)
        await h.run("curl https://example.com", background=True)
    else:
        started = asyncio.Event()

        async def send(action, payload):
            started.set()
            return mode != "send_failed"

        task = asyncio.create_task(h.call({"action": "run", "command": "curl https://example.com"}, send_event=send))
        await asyncio.wait_for(started.wait(), 2)
        if mode == "cancel":
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
        else:
            assert not (await task)["ok"]
    assert scoped_proxies[0][1].closed
    assert not scoped_proxies[0][1]._proxy._tasks

@pytest.mark.asyncio
async def test_scoped_app_stop_revokes_foreground_proxy_immediately_and_checks_owner(h, scoped_proxies):
    started = asyncio.Event()
    sent = []

    async def send(action, payload):
        sent.append(payload)
        started.set()
        return True

    task = asyncio.create_task(h.call({"action": "run", "command": "curl https://example.com"}, send_event=send))
    await asyncio.wait_for(started.wait(), 2)
    handle = scoped_proxies[0][1]
    try:
        assert not h.client.handle_app_stop("different-app", {"run_id": handle.run_id})
        assert not handle.closed
        assert h.client.handle_app_stop(ADDR, {"run_id": handle.run_id})
        assert handle.closed
        h.client.handle_done(ADDR, {"run_id": handle.run_id, "exit_code": 143, "stopped": True, "output": ""})
        assert (await task)["stopped"]
        await asyncio.gather(*h.client._tasks)
    finally:
        if not task.done():
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        await handle.close()
