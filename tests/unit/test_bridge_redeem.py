"""The host side of the ``mac`` bridge (Phase F3): tickets bound to the run and the exact
words, routing by the workspace's mode, cards and Touch ID from the policy, audit."""

from __future__ import annotations

import asyncio
import dataclasses
import os
from pathlib import Path
from typing import Any

import pytest

from agent_host.adapters.tools.shell.bridge import BridgeService
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.core.mac_bridge import TicketBook


class Modes:
    def __init__(self, mode: AccessMode | None) -> None:
        self.mode = mode

    def configured(self, workspace_id: str) -> bool:

        return self.mode_for(workspace_id) is not None


    def mode_for(self, workspace_id: str) -> AccessMode | None:
        return self.mode

    def folder_for(self, workspace_id: str) -> None:
        return None

    def folders_for(self, workspace_id: str) -> list:
        return []

    def read_only_folders(self) -> list[str]:
        return []


class Ctx:
    def __init__(self, answer: str = "once") -> None:
        self.answer = answer
        self.cards: list[Any] = []

    async def request_approval(self, request: Any) -> str:
        self.cards.append(request)
        return self.answer


def _service(tmp_path: Path, mode: AccessMode | None, *, clock=None) -> tuple[BridgeService, list]:
    audits: list = []
    book = TicketBook(clock=clock) if clock else TicketBook()
    service = BridgeService(tickets=book, roots=lambda: [tmp_path / "granted"],
                            access=lambda: Modes(mode), is_read_only=lambda argv: argv[0] == "ls",
                            audit=lambda e, d: audits.append((e, d)))
    (tmp_path / "granted").mkdir(exist_ok=True)
    return service, audits


def _call(service: BridgeService, run_id: str, argv: list[str], ticket) -> dict[str, Any]:
    raw = dataclasses.asdict(ticket) if ticket is not None else {}
    return asyncio.run(service.redeem({"run_id": run_id, "argv": argv, "ticket": raw}))


def test_tickets_minted_for_literal_calls_only() -> None:
    from agent_host.core.mac_bridge import DynamicMacCall, extract_mac_invocations

    assert extract_mac_invocations("ls && mac open report.pdf") == (("open", "report.pdf"),)
    assert extract_mac_invocations("echo mac open x") == ()
    with pytest.raises(DynamicMacCall):
        extract_mac_invocations("$(echo mac) open x")


def test_view_copy_for_a_document_in_a_granted_folder(tmp_path) -> None:
    service, audits = _service(tmp_path, AccessMode.EDIT)
    (tmp_path / "granted" / "report.pdf").write_bytes(b"%PDF")
    argv = ["open", str(tmp_path / "granted" / "report.pdf")]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    service.register_run("r1", Ctx(), "site")
    reply = _call(service, "r1", argv, ticket)
    assert reply == {"ok": True, "route": "host", "cwd": None, "open": {
        "kind": "view_copy", "target": os.path.realpath(tmp_path / "granted" / "report.pdf")}}
    assert audits[-1][1]["outcome"] == "allowed" and "argv_sha256" in audits[-1][1]
    assert "report.pdf" not in str(audits)  # the digest, never the words


@pytest.mark.parametrize("mutate", ["forged", "reused", "other_run", "other_words"])
def test_bad_tickets_are_refused(tmp_path, mutate) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    argv = ["notify", "done"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    service.register_run("r1", Ctx(), "site")
    service.register_run("r2", Ctx(), "site")
    if mutate == "forged":
        ticket = dataclasses.replace(ticket, signature="0" * 64)
    if mutate == "reused":
        assert _call(service, "r1", argv, ticket)["ok"] is True
    run, words = ("r2", argv) if mutate == "other_run" else ("r1", argv)
    if mutate == "other_words":
        words = ["notify", "something else"]
    assert _call(service, run, words, ticket)["ok"] is False


def test_expired_ticket_is_refused(tmp_path) -> None:
    now = [1000.0]
    service, _ = _service(tmp_path, AccessMode.FULL, clock=lambda: now[0])
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["notify", "x"])
    service.register_run("r1", Ctx(), "site")
    now[0] += 3600
    assert "expired" in _call(service, "r1", ["notify", "x"], ticket)["reason"]


def test_revoke_all_on_stop(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["notify", "x"])
    service.register_run("r1", Ctx(), "site")
    service.tickets.revoke_all()
    assert _call(service, "r1", ["notify", "x"], ticket)["ok"] is False


def test_edit_refuses_open_of_an_app(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.EDIT)
    argv = ["open", "-a", "Terminal"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    service.register_run("r1", Ctx(), "site")
    assert _call(service, "r1", argv, ticket)["ok"] is False


def test_full_sudo_routes_to_host_root(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    argv = ["sudo", "softwareupdate", "-l"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    service.register_run("r1", Ctx(), "site")
    assert _call(service, "r1", argv, ticket) == {"ok": True, "route": "host_root", "open": None,
                                                  "cwd": None}


def test_harm_guard_needs_owner_auth(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    argv = ["security", "find-generic-password", "-s", "github", "-w"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    ctx = Ctx(answer="deny")
    service.register_run("r1", ctx, "site")
    assert _call(service, "r1", argv, ticket)["ok"] is False
    assert ctx.cards and ctx.cards[0].requires_owner_auth is True


def test_a_call_after_the_run_ended_is_refused(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["notify", "x"])
    service.register_run("r1", Ctx(), "site")
    service.unregister_run("r1")
    assert "ended" in _call(service, "r1", ["notify", "x"], ticket)["reason"]


def test_inspect_path_sees_links_bundles_and_exec_bits(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.EDIT)
    granted = tmp_path / "granted"
    (granted / "Tool.app" / "Contents").mkdir(parents=True)
    (granted / "run.sh").write_text("#!/bin/sh\n")
    os.chmod(granted / "run.sh", 0o755)
    os.symlink(granted / "run.sh", granted / "link.sh")
    assert service.inspect_path(str(granted / "Tool.app")).is_bundle
    assert service.inspect_path(str(granted / "run.sh")).executable
    assert service.inspect_path(str(granted / "link.sh")).symlink_in_path
    assert service.inspect_path(str(tmp_path / "missing")) is None
    assert service.inspect_path("relative") is None


def test_mac_port_never_reaches_the_backends_own_port(tmp_path) -> None:
    service, audits = _service(tmp_path, AccessMode.FULL)
    service.protected_ports = lambda: (8765,)
    service.register_run("r1", Ctx(), "site")
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["port", "8765"])
    reply = _call(service, "r1", ["port", "8765"], ticket)
    assert reply["ok"] is False and "control channel" in reply["reason"]
    assert audits[-1][1]["outcome"] == "refused"
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["port", "5432"])
    assert _call(service, "r1", ["port", "5432"], ticket) == {"ok": True, "route": "host",
                                                              "open": None, "cwd": None}


def test_mac_port_card_names_the_port_in_edit(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.EDIT)
    ctx = Ctx(answer="once")
    service.register_run("r1", ctx, "site")
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["port", "5432"])
    assert _call(service, "r1", ["port", "5432"], ticket)["ok"] is True
    assert ctx.cards and "port 5432" in ctx.cards[0].reasons[0]
    assert ctx.cards[0].requires_owner_auth is False


def test_mac_port_refused_in_read_only(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.READ_ONLY)
    service.register_run("r1", Ctx(), "site")
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["port", "5432"])
    assert _call(service, "r1", ["port", "5432"], ticket)["ok"] is False


def test_a_run_that_ended_while_the_card_was_up_gets_nothing(tmp_path) -> None:
    service, audits = _service(tmp_path, AccessMode.EDIT)

    class EndsWhileAsking(Ctx):
        async def request_approval(self, request: Any) -> str:
            service.unregister_run("r1")  # Stop pressed while the card was showing
            return "once"

    service.register_run("r1", EndsWhileAsking(), "site")
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=["port", "5432"])
    reply = _call(service, "r1", ["port", "5432"], ticket)
    assert reply["ok"] is False and "ended" in reply["reason"]
    assert audits[-1][1]["outcome"] == "refused"


def test_a_host_command_starts_only_in_a_granted_folder_and_the_card_says_where(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    (tmp_path / "granted" / "proj").mkdir()
    service.register_run("r1", Ctx(), "site")
    argv = ["brew", "list"]

    def redeem(cwd: str) -> dict[str, Any]:
        ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
        return asyncio.run(service.redeem({"run_id": "r1", "argv": argv, "cwd": cwd,
                                           "ticket": dataclasses.asdict(ticket)}))

    inside = redeem(str(tmp_path / "granted" / "proj"))
    assert inside["ok"] and inside["cwd"] == os.path.realpath(tmp_path / "granted" / "proj")
    for outside in ("/", str(tmp_path), "relative", str(tmp_path / "granted" / "missing")):
        assert redeem(outside)["cwd"] is None  # the owner's home, never the agent's pick
    # A guarded command's card shows the folder it would run in.
    guarded = ["security", "find-generic-password", "-s", "x", "-w"]
    ctx = Ctx(answer="deny")
    service.register_run("r2", ctx, "site")
    ticket = service.tickets.mint(run_id="r2", lane_id="r2", argv=guarded)
    asyncio.run(service.redeem({"run_id": "r2", "argv": guarded, "cwd": "/etc",
                                "ticket": dataclasses.asdict(ticket)}))
    assert ctx.cards[0].detail.endswith("in your home folder")


def _hidden_mac_service(tmp_path: Path, roots: list[Path], blocked: Any) -> BridgeService:
    return BridgeService(tickets=TicketBook(), roots=lambda: roots, access=lambda: Modes(AccessMode.EDIT),
                         is_read_only=lambda argv: True, blocked=lambda: blocked)


def test_the_hidden_mac_sees_only_folders_free_of_always_blocked_locations(tmp_path) -> None:
    """Its guest paths are beyond the shell's checks, so a granted folder that is, or holds,
    an always-blocked location (keys, ~/Library, the agent's own install) is never shared."""
    from agent_host.contracts.ports.roots import BlockedEntry, BlockedSet, fold_path

    home = tmp_path / "home"
    site = home / "Projects" / "site"
    (site / "src").mkdir(parents=True)
    (home / ".ssh").mkdir()
    install = tmp_path / "agent"
    (install / "sub").mkdir(parents=True)
    blocked = BlockedSet((
        BlockedEntry(fold_path(os.path.realpath(home / ".ssh")), "SSH keys"),
        BlockedEntry(fold_path(os.path.realpath(install)), "The agent's own folder"),
    ))
    service = _hidden_mac_service(tmp_path, [site, home, install / "sub", tmp_path], blocked)
    service.register_run("r1", Ctx(), "general")  # no workspace folders: the granted ones
    argv = ["xcodebuild", "-version"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    reply = asyncio.run(service.redeem({"run_id": "r1", "argv": argv, "ticket": dataclasses.asdict(ticket),
                                        "cwd": str(site / "src")}))
    assert reply["ok"] is True and reply["route"] == "hidden_mac"
    # home holds ~/.ssh, install/sub is inside the agent's folder, tmp_path holds both.
    assert reply["share_roots"] == [os.path.realpath(site)]
    assert reply["cwd"] == os.path.realpath(site / "src")


def test_without_a_blocked_set_the_hidden_mac_sees_no_folders(tmp_path) -> None:
    site = tmp_path / "site"
    site.mkdir()
    service = _hidden_mac_service(tmp_path, [site], None)
    service.register_run("r1", Ctx(), "site")
    argv = ["sw_vers"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    reply = asyncio.run(service.redeem({"run_id": "r1", "argv": argv, "ticket": dataclasses.asdict(ticket)}))
    assert reply["route"] == "hidden_mac" and reply["share_roots"] == []


def test_host_routes_carry_no_share_list(tmp_path) -> None:
    service, _ = _service(tmp_path, AccessMode.FULL)
    service.register_run("r1", Ctx(), "site")
    argv = ["brew", "list"]
    ticket = service.tickets.mint(run_id="r1", lane_id="r1", argv=argv)
    reply = _call(service, "r1", argv, ticket)
    assert reply["route"] == "host" and "share_roots" not in reply
