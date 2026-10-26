"""The mac bridge: literal-call extraction, one-time tickets, and routing by mode."""

from __future__ import annotations

from dataclasses import replace

import pytest

from agent_host.contracts.types.agent_environment import (
    AccessMode,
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
    assert route(E, ["xcodebuild", "build"], is_read_only=ro).route is BridgeRoute.HIDDEN_MAC
    assert route(F, ["xcodebuild", "build"], is_read_only=ro).route is BridgeRoute.HOST
    assert route(R, ["ls", "/mac"], is_read_only=ro).route is BridgeRoute.HIDDEN_MAC
    refused = route(R, ["xcodebuild", "build"], is_read_only=ro)
    assert refused.route is None and refused.decision.verdict is Verdict.REFUSE


def test_builtins_reach_the_real_mac_scaled_by_mode() -> None:
    assert route(R, ["open", "x"], is_read_only=ro).route is None
    assert route(E, ["open", "x"], is_read_only=ro).route is BridgeRoute.HOST
    assert route(R, ["screen", "read"], is_read_only=ro).route is BridgeRoute.HOST
    assert route(R, ["screen", "click"], is_read_only=ro).route is None
    port = route(E, ["port", "11434"], is_read_only=ro)
    assert port.route is BridgeRoute.HOST and port.decision.verdict is Verdict.ASK
    assert route(F, ["port", "11434"], is_read_only=ro).decision.verdict is Verdict.ALLOW
    assert route(F, ["port", "99999"], is_read_only=ro).route is None


def test_sudo_only_in_full_access_as_root() -> None:
    assert route(E, ["sudo", "softwareupdate", "-l"], is_read_only=ro).route is None
    full = route(F, ["sudo", "softwareupdate", "-l"], is_read_only=ro)
    assert full.route is BridgeRoute.HOST_ROOT and full.decision.verdict is Verdict.ALLOW


def test_harm_guards_apply_through_the_bridge_in_full_access() -> None:
    decision = route(F, ["security", "find-generic-password", "-w"], is_read_only=ro).decision
    assert decision.verdict is Verdict.TOUCH_ID and decision.guard is HarmGuard.CREDENTIAL
    send = route(F, ["osascript", "-e", 'tell application "Mail" to send m'], is_read_only=ro)
    assert send.decision.guard is HarmGuard.SEND
    read_key = route(R, ["cat", "/mac/.ssh/id_rsa"], is_read_only=ro).decision
    assert read_key.verdict is Verdict.TOUCH_ID


def test_empty_argv_refused() -> None:
    assert route(F, [], is_read_only=ro).decision.verdict is Verdict.REFUSE
