"""The host side of the ``mac`` bridge (agent environment, Phase F).

A ``mac ...`` call inside the VM reaches the app only through agentd, which stamps the run
it came from (signed with the boot secret; the app checks it). The app then asks the
backend here (``bridge.redeem``): the one-time ticket must match the run and the exact
words, the owner's mode for the run's workspace decides the route (``core.mac_bridge``),
a card or Touch ID is asked on the run's own approval channel when the policy says so,
and the decision is audited before anything acts. The app executes only what this
returns, re-checking paths at use.
"""

from __future__ import annotations

import os
import shlex
import stat
import threading
from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from agent_host.contracts.ports.access import GENERAL_WORKSPACE_ID, AccessModes
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.agent_environment import (
    AccessMode, BridgeRoute, BridgeTicket, PathFacts, Verdict,
)
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.core.mac_bridge import TicketBook, TicketRejected, argv_digest, route

#: Folder suffixes macOS treats as one item (never revealed, never opened below Full).
BUNDLE_SUFFIXES = frozenset({".app", ".bundle", ".framework", ".plugin", ".kext", ".prefpane",
                             ".appex", ".xpc", ".qlgenerator", ".mdimporter", ".saver",
                             ".workflow", ".action", ".service"})


@dataclass
class _RunContext:
    ctx: Any
    workspace: str | None


class BridgeService:
    def __init__(self, *, tickets: TicketBook, roots: Callable[[], Sequence[Path]],
                 access: Callable[[], AccessModes | None],
                 is_read_only: Callable[[Sequence[str]], bool],
                 audit: Callable[[str, dict[str, Any]], None] | None = None,
                 blocked: Callable[[], BlockedSet | None] = lambda: None) -> None:
        self.tickets = tickets
        self._roots = roots
        self._blocked = blocked
        self._access = access
        self._is_read_only = is_read_only
        self._audit = audit
        self._runs: dict[str, _RunContext] = {}
        self._lock = threading.Lock()
        #: Mac ports `mac port` never opens (the backend's own IPC port; set at composition).
        self.protected_ports: Callable[[], Collection[int]] = lambda: ()

    def register_run(self, run_id: str, ctx: Any, workspace: str | None) -> None:
        with self._lock:
            self._runs[run_id] = _RunContext(ctx, workspace)

    def unregister_run(self, run_id: str) -> None:
        with self._lock:
            self._runs.pop(run_id, None)

    def inspect_path(self, path: str) -> PathFacts | None:
        """What is at ``path`` now: resolved, with every component checked for a link."""
        if not path.startswith("/") or "\x00" in path:
            return None
        symlink = False
        current = ""
        for part in path.strip("/").split("/"):
            current += "/" + part
            try:
                if stat.S_ISLNK(os.lstat(current).st_mode):
                    symlink = True
            except OSError:
                return None
        real = os.path.realpath(path)
        try:
            status = os.stat(real)
        except OSError:
            return None
        granted = [os.path.realpath(r) for r in self._roots()]
        inside = any(real == g or real.startswith(g.rstrip("/") + "/") for g in granted)
        is_dir = stat.S_ISDIR(status.st_mode)
        bundle = is_dir and (Path(real).suffix.lower() in BUNDLE_SUFFIXES
                             or os.path.exists(os.path.join(real, "Contents", "Info.plist")))
        return PathFacts(real_path=real, inside_granted=inside, symlink_in_path=symlink,
                         executable=bool(status.st_mode & 0o111) and not is_dir, is_dir=is_dir,
                         is_bundle=bundle)

    def host_cwd(self, raw: Any) -> str | None:
        """Where a host command may start: the folder the call ran from, resolved, only when
        it is inside a granted folder (the agent picks it); else None (the owner's home)."""
        if not isinstance(raw, str) or not raw.startswith("/") or "\x00" in raw or len(raw) > 4096:
            return None
        real = os.path.realpath(raw)
        granted = [os.path.realpath(r) for r in self._roots()]
        inside = any(real == g or real.startswith(g.rstrip("/") + "/") for g in granted)
        return real if inside and os.path.isdir(real) else None

    def share_roots(self, workspace: str | None = None) -> list[str]:
        """The folders the hidden Mac may see for a run of `workspace`: exactly its folders
        (inside a granted folder) when it has some, else the granted folders. Its guest paths
        are beyond the shell's checks, so a folder that is, or holds, an always-blocked
        location (keys, ~/Library, the agent's own install and stores) is never shared; no
        blocked set, none."""
        blocked = self._blocked()
        if blocked is None:
            return []
        granted = [os.path.realpath(r) for r in self._roots()]
        access = self._access()
        folders = access.folders_for(workspace) if access is not None and workspace else []
        if not folders and access is not None and workspace and workspace != GENERAL_WORKSPACE_ID \
                and access.mode_for(workspace) is not None:
            return []  # a project left without folders shares nothing (fail closed)
        candidates = [f.path for f in folders] if folders else [str(r) for r in self._roots()]
        shared: set[str] = set()
        for path in candidates:
            real = os.path.realpath(path)
            if not any(real == g or real.startswith(g.rstrip("/") + "/") for g in granted):
                continue  # a workspace folder no longer granted is never shared
            if blocked.touches(real) or blocked.touches(path):
                continue
            shared.add(real)
        return sorted(shared)

    async def redeem(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """The decision for one ``mac`` call (``{ok, reason}`` or ``{ok, route, open, cwd}``).
        ``cwd`` is the only folder a host command may start in (None: the owner's home)."""
        run_id, argv, raw = params.get("run_id"), params.get("argv"), params.get("ticket")
        if not isinstance(run_id, str) or not isinstance(argv, list) or not argv \
                or not all(isinstance(word, str) for word in argv) or not isinstance(raw, dict):
            return {"ok": False, "reason": "malformed bridge request"}
        try:
            ticket = BridgeTicket(ticket_id=str(raw["ticket_id"]), run_id=str(raw["run_id"]),
                                  lane_id=str(raw["lane_id"]), argv_digest=str(raw["argv_digest"]),
                                  expires_at=float(raw["expires_at"]), epoch=int(raw["epoch"]),
                                  signature=str(raw["signature"]))
        except (KeyError, TypeError, ValueError):
            return {"ok": False, "reason": "malformed ticket"}
        if ticket.run_id != run_id:
            return {"ok": False, "reason": "the ticket belongs to another run"}
        try:
            # The run is the attested identity (agentd stamps it; tickets are bound to it).
            self.tickets.redeem(ticket, lane_id=run_id, argv=argv)
        except TicketRejected as exc:
            return {"ok": False, "reason": f"mac: {exc}"}
        with self._lock:
            run = self._runs.get(run_id)
        if run is None:
            return {"ok": False, "reason": "mac: the command this call belongs to has ended"}
        if len(argv) == 2 and argv[0] == "port" and argv[1].isdigit() \
                and int(argv[1]) in set(self.protected_ports()):
            reason = "mac: that port is the agent's own control channel"
            self._log(run_id, argv, "refused", reason)
            return {"ok": False, "reason": reason}
        access = self._access()
        chosen = access.mode_for(run.workspace) if access is not None and run.workspace else None
        mode = chosen or AccessMode.EDIT  # no chosen mode: Edit's rules, with their cards
        decision = route(mode, argv, is_read_only=self._is_read_only,
                         inspect_path=self.inspect_path)
        verdict = decision.decision.verdict
        if verdict is Verdict.REFUSE or decision.route is None:
            self._log(run_id, argv, "refused", decision.decision.reason)
            return {"ok": False, "reason": decision.decision.reason}
        host = decision.route.value in ("host", "host_root") and decision.open_plan is None
        hidden = decision.route is BridgeRoute.HIDDEN_MAC
        cwd = self.host_cwd(params.get("cwd")) if host or hidden else None
        if verdict in (Verdict.ASK, Verdict.TOUCH_ID):
            where = (f"in {cwd}" if cwd else "in your home folder") if host else None
            if not await self._ask(run.ctx, argv, owner_auth=verdict is Verdict.TOUCH_ID, where=where):
                self._log(run_id, argv, "denied", decision.decision.reason)
                return {"ok": False, "reason": "mac: the owner didn't allow this"}
            with self._lock:
                still_running = self._runs.get(run_id) is run
            if not still_running:  # the command ended (or was stopped) while the card was up
                reason = "mac: the command this call belongs to has ended"
                self._log(run_id, argv, "refused", reason)
                return {"ok": False, "reason": reason}
        self._log(run_id, argv, "allowed", decision.decision.reason, route=decision.route.value)
        plan = decision.open_plan
        answer: dict[str, Any] = {
            "ok": True, "route": decision.route.value,
            "open": {"kind": plan.kind.value, "target": plan.target} if plan else None, "cwd": cwd}
        if hidden:
            answer["share_roots"] = self.share_roots(run.workspace)
        return answer

    async def _ask(self, ctx: Any, argv: Sequence[str], *, owner_auth: bool,
                   where: str | None = None) -> bool:
        request_approval = getattr(ctx, "request_approval", None)
        if request_approval is None:
            return False
        if len(argv) == 2 and argv[0] == "port":
            title = "Let the agent reach a service on your Mac"
            reasons: tuple[str, ...] = (
                f"Opens your Mac's port {argv[1]} to this command in the agent's environment "
                "until it ends (no other command there can reach it)",)
        else:
            title = "Let the agent act on your Mac"
            reasons = ("A command in the agent's environment calls the Mac through the bridge",)
        detail = "mac " + shlex.join(argv) + (f"\n{where}" if where else "")
        request = ApprovalRequest(
            tool="shell", title=title, detail=detail, reasons=reasons,
            risk="high" if owner_auth else "medium", offers_always=False,
            requires_owner_auth=owner_auth)
        exempt = getattr(ctx, "timeout_exempt", None)
        if callable(exempt):
            with exempt():
                decision = await request_approval(request)
        else:
            decision = await request_approval(request)
        return decision in ("once", "always")

    def _log(self, run_id: str, argv: Sequence[str], outcome: str, reason: str,
             route: str | None = None) -> None:
        if self._audit is None:
            return
        try:  # the digest of the words, never the words
            self._audit("shell.bridge", {"run_id": run_id, "argv_sha256": argv_digest(argv),
                                         "program": argv[0] if argv else "", "outcome": outcome,
                                         "route": route, "reason": reason})
        except Exception:  # noqa: BLE001 - audit failure refuses nothing already decided
            pass
