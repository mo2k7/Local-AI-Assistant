"""The ``mac`` bridge: one-time tickets and routing for calls from the VM to the Mac.

Only the agent's own commands may use the bridge. Before a command runs, the backend
finds each literal ``mac ...`` invocation in it and mints a ticket bound to those exact
words, the lane and the run. A program in the VM that calls ``mac`` on its own (a
script, a package's install hook) has no ticket and is refused. Extraction can miss a
call; a missed call simply has no ticket, so the bridge fails closed.
"""

from __future__ import annotations

import hashlib
import hmac
import re
import secrets
import shlex
import time
from collections.abc import Callable, Sequence
from pathlib import PurePosixPath
from urllib.parse import urlparse

from agent_host.contracts.types.agent_environment import (
    AccessMode,
    BridgeDecision,
    BridgeRoute,
    BridgeTicket,
    Capability,
    OpenKind,
    OpenPlan,
    PathFacts,
    PolicyDecision,
    Verdict,
)
from agent_host.core.access_policy import classify_command_harm, decide

_SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&"}
_LAUNCHERS = {"xargs", "eval", "env", "exec", "command", "nohup", "time", "sudo", "nice",
              "timeout", "watch", "parallel", "builtin"}
_DYNAMIC = re.compile(r"[$`*?\[]")
_SUBSHELL = re.compile(r"(\$\(|`)[^)`]*\bmac\b")
_INNER_SHELL = re.compile(r"(^|[;&|(]\s*)mac(\s|$)")
_KEYWORDS = {"then", "do", "else", "elif", "if", "while", "until", "!", "{"}
_ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
# Constructs shlex can't model the way bash does. Data inside a heredoc must never look
# like a command position (that would mint a ticket for words that are only text).
_UNMODELED = re.compile(r"<<|<\(|>\(|\\\r?\n")
_MAC_WORD = re.compile(r"\bmac\b")
BUILTINS = {"open", "clipboard", "notify", "screen", "port"}
# An allowlist, not a denylist: only inert document types a viewer shows. No active
# content (HTML, SVG, Office macros); those open only as a Full Access host command.
_VIEWABLE = frozenset({
    "pdf", "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "txt", "md", "csv",
    "tsv", "json", "log", "mp4", "mov", "m4a", "mp3", "wav",
})
# A strict absolute web URL: host, optional port, no whitespace or control characters.
_WEB_URL = re.compile(r"^https?://[A-Za-z0-9.-]+(?::\d{1,5})?(?:[/?#][^\s\x00-\x1f\x7f]*)?$")


class DynamicMacCall(ValueError):
    """A ``mac`` call whose words aren't literal, so no ticket can cover it."""


class TicketRejected(PermissionError):
    pass


def _is_mac(word: str) -> bool:
    return word == "mac" or word.endswith("/mac")


def extract_mac_invocations(command: str) -> tuple[tuple[str, ...], ...]:
    """Every literal ``mac ...`` call at a command position, as argv after ``mac``."""
    if _SUBSHELL.search(command):
        raise DynamicMacCall("mac inside $(...) or backticks; write the mac command out in full.")
    if _UNMODELED.search(command) and _MAC_WORD.search(command):
        raise DynamicMacCall(
            "mac can't be combined with heredocs, <(...) or line continuations; "
            "run the mac command on its own.")
    lexer = shlex.shlex(command.replace("\n", ";"), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        words = list(lexer)
    except ValueError as exc:
        raise DynamicMacCall(f"can't read the command: {exc}") from exc
    calls: list[tuple[str, ...]] = []
    at_start, previous = True, ""
    i = 0
    while i < len(words):
        word = words[i]
        if word in _SEPARATORS:
            at_start, previous = True, word
            i += 1
            continue
        if _is_mac(word) and not at_start and previous in _LAUNCHERS:
            raise DynamicMacCall(f"`{previous} mac` isn't allowed; run mac directly.")
        if previous in {"-c"} and _INNER_SHELL.search(word):
            raise DynamicMacCall("mac inside `sh -c`; run mac directly.")
        if at_start and (word in _KEYWORDS or _ASSIGNMENT.match(word)):
            previous = word
            i += 1
            continue
        if at_start and _is_mac(word):
            argv: list[str] = []
            i += 1
            while i < len(words) and words[i] not in _SEPARATORS:
                if words[i] in {">", "<", ">>", "2>", "<<"}:
                    i += 2
                    continue
                argv.append(words[i])
                i += 1
            if not argv:
                raise DynamicMacCall("mac needs a command.")
            if any(_DYNAMIC.search(token) for token in argv):
                raise DynamicMacCall("mac words must be literal (no $, `, or wildcards).")
            calls.append(tuple(argv))
            at_start, previous = False, ""
            continue
        at_start, previous = False, word
        i += 1
    return tuple(calls)


def argv_digest(argv: Sequence[str]) -> str:
    h = hashlib.sha256()
    for token in argv:
        data = token.encode("utf-8", "surrogatepass")
        h.update(len(data).to_bytes(4, "big"))
        h.update(data)
    return h.hexdigest()


class TicketBook:
    """Mints and redeems one-time bridge tickets (HMAC-signed, expiring, revocable)."""

    def __init__(self, key: bytes | None = None, *, ttl_s: float = 120.0,
                 clock: Callable[[], float] = time.time) -> None:
        self._key = key or secrets.token_bytes(32)
        self._ttl, self._clock = ttl_s, clock
        self._epoch = 0
        self._used: dict[str, float] = {}

    def _sign(self, ticket_id: str, run_id: str, lane_id: str, digest: str,
              expires_at: float, epoch: int) -> str:
        message = "\x1f".join([ticket_id, run_id, lane_id, digest, repr(expires_at), str(epoch)])
        return hmac.new(self._key, message.encode(), hashlib.sha256).hexdigest()

    def mint(self, *, run_id: str, lane_id: str, argv: Sequence[str]) -> BridgeTicket:
        ticket_id, digest = secrets.token_hex(16), argv_digest(argv)
        expires_at = self._clock() + self._ttl
        return BridgeTicket(ticket_id, run_id, lane_id, digest, expires_at, self._epoch,
                            self._sign(ticket_id, run_id, lane_id, digest, expires_at,
                                       self._epoch))

    def mint_for_command(self, command: str, *, run_id: str, lane_id: str,
                         ) -> tuple[BridgeTicket, ...]:
        return tuple(self.mint(run_id=run_id, lane_id=lane_id, argv=argv)
                     for argv in extract_mac_invocations(command))

    def redeem(self, ticket: BridgeTicket, *, lane_id: str, argv: Sequence[str]) -> None:
        """``lane_id`` must come from the kernel (the caller's cgroup), never the caller."""
        now = self._clock()
        self._used = {k: v for k, v in self._used.items() if v > now}
        expected = self._sign(ticket.ticket_id, ticket.run_id, ticket.lane_id,
                              ticket.argv_digest, ticket.expires_at, ticket.epoch)
        if not hmac.compare_digest(expected, ticket.signature):
            raise TicketRejected("forged ticket")
        if ticket.epoch != self._epoch:
            raise TicketRejected("the bridge was closed (Stop) after this ticket was made")
        if now >= ticket.expires_at:
            raise TicketRejected("ticket expired")
        if ticket.ticket_id in self._used:
            raise TicketRejected("ticket already used")
        if ticket.lane_id != lane_id:
            raise TicketRejected("ticket belongs to another lane")
        if ticket.argv_digest != argv_digest(argv):
            raise TicketRejected("words differ from the agent's command")
        self._used[ticket.ticket_id] = ticket.expires_at

    def revoke_all(self) -> None:
        """Kill switch: every outstanding ticket stops working at once."""
        self._epoch += 1


def plan_open(targets: Sequence[str],
              inspect_path: Callable[[str], PathFacts | None]) -> OpenPlan | None:
    """The safe way to honour ``mac open`` below Full Access, or None (a host command).

    One strict http(s) URL goes to the browser. One file must resolve inside a granted
    folder with no symlink anywhere in its path, no executable bit, and an allowlisted
    document type; it is shown as a host-owned copy (OpenKind.VIEW_COPY). A plain folder
    is only revealed in Finder; a bundle folder (``.app`` and the like) never is.
    """
    if len(targets) != 1:
        return None
    target = targets[0]
    if _WEB_URL.match(target):
        parsed = urlparse(target)
        if parsed.scheme in {"http", "https"} and parsed.hostname:
            return OpenPlan(OpenKind.WEB_PAGE, target)
        return None
    if target.startswith("-") or ":" in target.split("/", 1)[0]:
        return None  # a flag, or anything scheme-like that `open` might read as a URL
    facts = inspect_path(target)
    if facts is None or not facts.inside_granted or facts.symlink_in_path:
        return None
    if facts.is_dir:
        return None if facts.is_bundle else OpenPlan(OpenKind.REVEAL, facts.real_path)
    if facts.executable:
        return None
    if PurePosixPath(facts.real_path).suffix.lower().lstrip(".") not in _VIEWABLE:
        return None
    return OpenPlan(OpenKind.VIEW_COPY, facts.real_path)


def route(mode: AccessMode, argv: Sequence[str], *,
          is_read_only: Callable[[Sequence[str]], bool],
          inspect_path: Callable[[str], PathFacts | None]) -> BridgeDecision:
    """Where one ``mac`` call runs and whether the mode allows it.

    ``inspect_path`` resolves a path on the host and reports :class:`PathFacts`; the
    executor must repeat the check at use (see :class:`OpenKind`). ``mac screen`` acts
    are routed here but their target app is checked by the computer-use Guard at act
    time (approved apps only below Full Access).
    """
    if not argv:
        return BridgeDecision(None, PolicyDecision(Verdict.REFUSE, "mac needs a command."))
    head = argv[0]
    guard = classify_command_harm(list(argv))
    if head in BUILTINS:
        if head == "port":
            if len(argv) != 2 or not argv[1].isdigit() or not 1 <= int(argv[1]) <= 65535:
                return BridgeDecision(None, PolicyDecision(Verdict.REFUSE, "usage: mac port N"))
            capability = Capability.LOCAL_SERVICE
        elif head == "screen":
            capability = (Capability.SCREEN_READ if list(argv[1:]) == ["read"]
                          else Capability.SCREEN_ACT)
        elif head == "open":
            plan = plan_open(argv[1:], inspect_path)
            if plan is None:
                decision = decide(mode, Capability.HOST_COMMAND, guard)
                return BridgeDecision(
                    None if decision.verdict is Verdict.REFUSE else BridgeRoute.HOST, decision)
            decision = decide(mode, Capability.HOST_ACTION, guard)
            return BridgeDecision(
                None if decision.verdict is Verdict.REFUSE else BridgeRoute.HOST, decision,
                plan if decision.verdict is not Verdict.REFUSE else None)
        elif head == "clipboard":
            # Writing from stdin is a host action; reading takes the owner's data from
            # outside the folders; anything else isn't a clipboard call.
            capability = {(): Capability.HOST_ACTION, ("read",): Capability.OUTSIDE_FOLDERS}.get(
                tuple(argv[1:]), Capability.HOST_COMMAND)
        else:
            capability = Capability.HOST_ACTION
        decision = decide(mode, capability, guard)
        return BridgeDecision(None if decision.verdict is Verdict.REFUSE else BridgeRoute.HOST,
                              decision)
    if head == "sudo":
        decision = decide(mode, Capability.HOST_ADMIN, guard)
        return BridgeDecision(
            None if decision.verdict is Verdict.REFUSE else BridgeRoute.HOST_ROOT, decision)
    if mode is AccessMode.FULL:
        return BridgeDecision(BridgeRoute.HOST, decide(mode, Capability.HOST_COMMAND, guard))
    if mode is AccessMode.READ_ONLY and not is_read_only(argv):
        return BridgeDecision(None, PolicyDecision(
            Verdict.REFUSE, "Read Only runs look-only Mac commands; this one changes things."))
    capability = (Capability.FOLDERS_READ if mode is AccessMode.READ_ONLY
                  else Capability.FOLDERS_WRITE)
    decision = decide(mode, capability, guard)
    return BridgeDecision(
        None if decision.verdict is Verdict.REFUSE else BridgeRoute.HIDDEN_MAC, decision)


def ticket_command_text(argv: Sequence[str]) -> str:
    return shlex.join(argv)
