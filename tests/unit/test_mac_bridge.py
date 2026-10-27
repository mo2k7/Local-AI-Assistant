"""The mac bridge: literal-call extraction, one-time tickets, and routing by mode."""

from __future__ import annotations

from dataclasses import replace

import pytest

from agent_host.contracts.types.agent_environment import (
    AccessMode,
    OpenKind,
    PathFacts,
    BridgeRoute,
    HarmGuard,
    Verdict,
)
from agent_host.core.mac_bridge import (
    DynamicMacCall,
    TicketBook,
    TicketRejected,
    extract_mac_invocations,
    route,
)

R, E, F = AccessMode.READ_ONLY, AccessMode.EDIT, AccessMode.FULL


def ro(argv: object) -> bool:
    return list(argv)[0] in {"ls", "cat", "defaults"}  # type: ignore[call-overload]


def inspect(path: str) -> PathFacts | None:
    inside = path.startswith("/mac/") or not path.startswith("/")
    return PathFacts(real_path=path if path.startswith("/") else f"/mac/site/{path}",
                     inside_granted=inside, symlink_in_path="link" in path,
                     executable=path.endswith(".bin.txt"), is_dir=path.endswith("/"),
                     is_bundle=path.rstrip("/").endswith(".app"))


@pytest.mark.parametrize(
    ("command", "calls"),
    [
        ("mac open dist/index.html", [("open", "dist/index.html")]),
        ("npm run build && mac open dist/index.html; mac notify done",
         [("open", "dist/index.html"), ("notify", "done")]),
        ("mac xcodebuild -scheme 'My App' build", [("xcodebuild", "-scheme", "My App", "build")]),
        ("mac ls > out.txt", [("ls",)]),
        ("FOO=1 mac port 11434", [("port", "11434")]),
        ("if true; then mac notify hi; fi", [("notify", "hi")]),
        ("echo mac is great", []),
        ("ls -la\nmac clipboard", [("clipboard",)]),
        ("/usr/local/bin/mac screen read", [("screen", "read")]),
    ],
)
def test_extracts_literal_calls(command: str, calls: list[tuple[str, ...]]) -> None:
    assert list(extract_mac_invocations(command)) == calls


@pytest.mark.parametrize(
    "command",
    ["mac $CMD", "mac open *.html", "echo x | xargs mac open", "eval mac ls",
     "bash -c 'mac ls'", "x=$(mac ls)", "echo `mac ls`", "sudo mac ls", "mac",
     "mac 'unterminated"],
)
def test_dynamic_calls_are_refused(command: str) -> None:
    with pytest.raises(DynamicMacCall):
        extract_mac_invocations(command)


def make_book(now: list[float]) -> TicketBook:
    return TicketBook(b"k" * 32, ttl_s=120.0, clock=lambda: now[0])


def test_ticket_round_trip_is_one_time() -> None:
    now = [100.0]
    book = make_book(now)
    (ticket,) = book.mint_for_command("mac open a.html", run_id="r1", lane_id="lane-2")
    book.redeem(ticket, lane_id="lane-2", argv=["open", "a.html"])
    with pytest.raises(TicketRejected, match="already used"):
        book.redeem(ticket, lane_id="lane-2", argv=["open", "a.html"])


@pytest.mark.parametrize(
    ("mutate", "lane", "argv", "reason"),
    [
        (lambda t: t, "lane-3", ["open", "a.html"], "another lane"),
        (lambda t: t, "lane-2", ["open", "evil.html"], "words differ"),
        (lambda t: replace(t, lane_id="lane-3"), "lane-3", ["open", "a.html"], "forged"),
        (lambda t: replace(t, expires_at=t.expires_at + 999), "lane-2", ["open", "a.html"],
         "forged"),
    ],
)
def test_ticket_rejections(mutate, lane, argv, reason) -> None:  # type: ignore[no-untyped-def]
    now = [100.0]
    book = make_book(now)
    ticket = book.mint(run_id="r1", lane_id="lane-2", argv=["open", "a.html"])
    with pytest.raises(TicketRejected, match=reason):
        book.redeem(mutate(ticket), lane_id=lane, argv=argv)


def test_ticket_expires() -> None:
    now = [100.0]
    book = make_book(now)
    ticket = book.mint(run_id="r1", lane_id="l", argv=["ls"])
    now[0] = 221.0
    with pytest.raises(TicketRejected, match="expired"):
        book.redeem(ticket, lane_id="l", argv=["ls"])


def test_kill_switch_revokes_outstanding_tickets() -> None:
    now = [100.0]
    book = make_book(now)
    ticket = book.mint(run_id="r1", lane_id="l", argv=["ls"])
    book.revoke_all()
    with pytest.raises(TicketRejected, match="closed"):
        book.redeem(ticket, lane_id="l", argv=["ls"])
    fresh = book.mint(run_id="r1", lane_id="l", argv=["ls"])
    book.redeem(fresh, lane_id="l", argv=["ls"])


def test_ticket_from_other_book_is_forged() -> None:
    now = [100.0]
    ticket = make_book(now).mint(run_id="r", lane_id="l", argv=["ls"])
    with pytest.raises(TicketRejected, match="forged"):
        TicketBook(b"x" * 32, clock=lambda: now[0]).redeem(ticket, lane_id="l", argv=["ls"])


def test_commands_route_to_hidden_mac_below_full_and_host_in_full() -> None:
    assert route(E, ["xcodebuild", "build"], is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HIDDEN_MAC
    assert route(F, ["xcodebuild", "build"], is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HOST
    assert route(R, ["ls", "/mac"], is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HIDDEN_MAC
    refused = route(R, ["xcodebuild", "build"], is_read_only=ro, inspect_path=inspect)
    assert refused.route is None and refused.decision.verdict is Verdict.REFUSE


def test_builtins_reach_the_real_mac_scaled_by_mode() -> None:
    assert route(R, ["open", "x"], is_read_only=ro, inspect_path=inspect).route is None
    assert route(E, ["open", "x.pdf"], is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HOST
    assert route(R, ["screen", "read"], is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HOST
    assert route(R, ["screen", "click"], is_read_only=ro, inspect_path=inspect).route is None
    port = route(E, ["port", "11434"], is_read_only=ro, inspect_path=inspect)
    assert port.route is BridgeRoute.HOST and port.decision.verdict is Verdict.ASK
    assert route(F, ["port", "11434"], is_read_only=ro, inspect_path=inspect).decision.verdict is Verdict.ALLOW
    assert route(F, ["port", "99999"], is_read_only=ro, inspect_path=inspect).route is None


def test_sudo_only_in_full_access_as_root() -> None:
    assert route(E, ["sudo", "softwareupdate", "-l"], is_read_only=ro, inspect_path=inspect).route is None
    full = route(F, ["sudo", "softwareupdate", "-l"], is_read_only=ro, inspect_path=inspect)
    assert full.route is BridgeRoute.HOST_ROOT and full.decision.verdict is Verdict.ALLOW


def test_harm_guards_apply_through_the_bridge_in_full_access() -> None:
    decision = route(F, ["security", "find-generic-password", "-w"], is_read_only=ro, inspect_path=inspect).decision
    assert decision.verdict is Verdict.TOUCH_ID and decision.guard is HarmGuard.CREDENTIAL
    send = route(F, ["osascript", "-e", 'tell application "Mail" to send m'], is_read_only=ro, inspect_path=inspect)
    assert send.decision.guard is HarmGuard.SEND
    read_key = route(R, ["cat", "/mac/.ssh/id_rsa"], is_read_only=ro, inspect_path=inspect).decision
    assert read_key.verdict is Verdict.TOUCH_ID


def test_empty_argv_refused() -> None:
    assert route(F, [], is_read_only=ro, inspect_path=inspect).decision.verdict is Verdict.REFUSE


@pytest.mark.parametrize(
    "command",
    ["cat <<EOF\nmac open x\nEOF", "cat <<<'mac ls'", "diff <(mac ls) b", "mac open \\\nx"],
)
def test_constructs_shlex_cannot_model_are_refused(command: str) -> None:
    with pytest.raises(DynamicMacCall, match="on its own"):
        extract_mac_invocations(command)


def test_heredoc_without_mac_is_fine() -> None:
    assert extract_mac_invocations("cat <<EOF\nhello\nEOF") == ()


@pytest.mark.parametrize(
    "argv",
    [["open", "-a", "Terminal"], ["open", "evil.command"], ["open", "/Applications/Calculator.app"],
     ["open", "x-apple.systempreferences:com.apple.preference.security"],
     ["open", "file:///etc/passwd"], ["open", "/Users/me/secret.txt"], ["open", "a.html", "b.html"],
     ["open", "Install.pkg"], ["open", "run.sh"], ["clipboard", "read"], ["clipboard", "--x"]],
)
def test_open_and_clipboard_cannot_escape_below_full_access(argv: list[str]) -> None:
    edit = route(E, argv, is_read_only=ro, inspect_path=inspect)
    assert edit.route is None and edit.decision.verdict is Verdict.REFUSE
    assert route(F, argv, is_read_only=ro, inspect_path=inspect).route is BridgeRoute.HOST


@pytest.mark.parametrize("argv", [["open", "dist/report.pdf"], ["open", "https://example.com"],
                                  ["open", "/mac/site/report.pdf"], ["clipboard"]])
def test_safe_host_actions_allowed_in_edit(argv: list[str]) -> None:
    decision = route(E, argv, is_read_only=ro, inspect_path=inspect)
    assert decision.route is BridgeRoute.HOST and decision.decision.verdict is Verdict.ALLOW


@pytest.mark.parametrize(
    ("target", "kind"),
    [("https://example.com/a?b=1", OpenKind.WEB_PAGE), ("dist/report.pdf", OpenKind.VIEW_COPY),
     ("/mac/site/report.pdf", OpenKind.VIEW_COPY), ("/mac/site/", OpenKind.REVEAL)],
)
def test_safe_open_plans(target: str, kind: OpenKind) -> None:
    decision = route(E, ["open", target], is_read_only=ro, inspect_path=inspect)
    assert decision.open_plan is not None and decision.open_plan.kind is kind


@pytest.mark.parametrize(
    "target",
    ["/mac/site/link/report.pdf", "/mac/site/tool.bin.txt", "/mac/site/Evil.app/",
     "/mac/site/archive.zip", "/mac/site/noextension", "dist/index.html", "x.svg", "https://exa mple.com", "http://",
     "https://example.com/\x07", "javascript:alert(1)", "//evil.example/x"],
)
def test_unsafe_open_targets_are_host_commands(target: str) -> None:
    edit = route(E, ["open", target], is_read_only=ro, inspect_path=inspect)
    assert edit.route is None and edit.open_plan is None
    full = route(F, ["open", target], is_read_only=ro, inspect_path=inspect)
    assert full.route is BridgeRoute.HOST and full.open_plan is None


def test_the_model_is_told_how_to_reach_the_mac_from_the_shell() -> None:
    """`mac` only works when the model writes it literally; without this it never would."""
    from agent_host.system_prompt import format_tool_belt

    shell = {"name": "shell", "description": "Run a terminal command",
             "parameters": {"type": "object", "properties": {"command": {"type": "string"}}}}
    belt = format_tool_belt([shell])
    line = next(text for text in belt.splitlines() if "`mac <command>`" in text)
    for words in ("`mac xcodebuild -version`", "hidden Mac", "read-only unless the command is an approved edit",
                  "/Volumes/My Shared Files/<folder>-<id>", "Full Access", "literally"):
        assert words in line, words
    assert "`mac <command>`" not in format_tool_belt([{**shell, "name": "files"}])
