"""Access policy: one table maps (access mode, capability) to a verdict.

The three harm guards (purchase, send, credential) ask for Touch ID in every mode
where the action is possible at all. Command harm detection is best-effort pattern
matching: a script can disguise a send, so it is a tripwire, not a proof.
"""

from __future__ import annotations

import re
import shlex
from collections.abc import Sequence

from agent_host.contracts.types.agent_environment import (
    AccessMode,
    Capability,
    HarmGuard,
    PolicyDecision,
    Verdict,
)

_R, _E, _F = AccessMode.READ_ONLY, AccessMode.EDIT, AccessMode.FULL
_A, _Q, _X = Verdict.ALLOW, Verdict.ASK, Verdict.REFUSE

# Capability -> (Read Only, Edit, Full)
_TABLE: dict[Capability, tuple[Verdict, Verdict, Verdict]] = {
    Capability.VM_ANYTHING: (_A, _A, _A),
    Capability.FOLDERS_READ: (_A, _A, _A),
    Capability.FOLDERS_WRITE: (_X, _A, _A),
    Capability.OUTSIDE_FOLDERS: (_X, _X, _A),
    Capability.HOST_COMMAND: (_X, _X, _A),
    Capability.HOST_ADMIN: (_X, _X, _A),
    Capability.NETWORK_DOWNLOAD: (_A, _A, _A),
    Capability.NETWORK_UPLOAD: (_Q, _Q, _A),
    Capability.CREDENTIAL_USE: (_X, _Q, _A),
    Capability.HOST_ACTION: (_X, _A, _A),
    Capability.LOCAL_SERVICE: (_X, _Q, _A),
    Capability.SCREEN_READ: (_A, _A, _A),
    Capability.SCREEN_ACT: (_X, _A, _A),
    Capability.SCREEN_ANY_APP: (_X, _X, _A),
}

_MODE_INDEX = {_R: 0, _E: 1, _F: 2}
_MODE_NAME = {_R: "Read Only", _E: "Edit Approved Files", _F: "Full Access"}
_NEEDS = {_E: "Edit Approved Files or Full Access", _F: "Full Access"}


def decide(
    mode: AccessMode, capability: Capability, guard: HarmGuard | None = None
) -> PolicyDecision:
    """The verdict for one action. A harm guard upgrades any non-refusal to Touch ID."""
    verdict = _TABLE[capability][_MODE_INDEX[mode]]
    if verdict is Verdict.REFUSE:
        lowest = next(m for m in (_E, _F) if _TABLE[capability][_MODE_INDEX[m]] is not _X)
        return PolicyDecision(
            Verdict.REFUSE, f"{_MODE_NAME[mode]} can't do this; it needs {_NEEDS[lowest]}.", guard
        )
    if guard is not None:
        return PolicyDecision(Verdict.TOUCH_ID, f"Touch ID: this {guard.value}s.", guard)
    reason = "Asks once." if verdict is Verdict.ASK else "Allowed."
    return PolicyDecision(verdict, reason)


# --- best-effort harm detection for command text -------------------------------------------

_CREDENTIAL_PROGRAMS = {
    ("security", "find-generic-password"), ("security", "find-internet-password"),
    ("security", "dump-keychain"), ("security", "export"), ("gh", "auth"),
    ("op", "read"), ("op", "item"), ("pass", "show"), ("aws", "configure"),
}
_CREDENTIAL_PATH = re.compile(
    r"(^|/)(\.ssh/id_[^/\s]*|\.aws/credentials|\.netrc|\.git-credentials|\.npmrc|\.pypirc"
    r"|\.docker/config\.json|\.kube/config|[^/\s]+\.(pem|p12|key))$",
    re.IGNORECASE,
)
_SEND_PROGRAMS = {"mail", "mailx", "sendmail", "msmtp", "mutt", "swaks"}
_SEND_TEXT = re.compile(
    r"(tell\s+application\s+\"?(mail|messages|whatsapp|slack|telegram|signal)\"?[\s\S]*\bsend\b"
    r"|hooks\.slack\.com|slack\.com/api/chat\.postmessage|discord(app)?\.com/api/webhooks"
    r"|api\.telegram\.org/bot[^\s]*/send|api\.twilio\.com|api\.sendgrid\.com|api\.mailgun\.net"
    r"|gmail\.googleapis\.com/[^\s]*/send|graph\.microsoft\.com/[^\s]*/sendmail)",
    re.IGNORECASE,
)
_PURCHASE_TEXT = re.compile(
    r"(\bmas\s+purchase\b|api\.stripe\.com/v1/(charges|payment_intents|checkout)"
    r"|tell\s+application\s+\"?app store\"?[\s\S]*\b(buy|purchase|get)\b)",
    re.IGNORECASE,
)
_READERS = {"cat", "less", "more", "head", "tail", "cp", "scp", "rsync", "base64", "xxd", "strings",
            "open", "pbcopy", "curl", "grep", "rg", "sed", "awk", "tar", "zip"}


_SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&"}


def _program_words(text: str, fallback: Sequence[str]) -> list[str]:
    """The words in command position (first word of each pipeline/list segment)."""
    lexer = shlex.shlex(text.replace("\n", ";"), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        words = list(lexer)
    except ValueError:
        return list(fallback[:1])
    programs, at_start = [], True
    for word in words:
        if word in _SEPARATORS:
            at_start = True
        elif at_start and "=" not in word.split("/", 1)[0]:
            programs.append(word)
            at_start = False
    return programs


def classify_command_harm(command: str | Sequence[str]) -> HarmGuard | None:
    """Best-effort: which harm guard (if any) a shell command trips."""
    text = command if isinstance(command, str) else shlex.join(command)
    try:
        words = shlex.split(text) if isinstance(command, str) else list(command)
    except ValueError:
        words = text.split()
    if _PURCHASE_TEXT.search(text):
        return HarmGuard.PURCHASE
    if _SEND_TEXT.search(text) or any(
        w.rsplit("/", 1)[-1] in _SEND_PROGRAMS for w in _program_words(text, words)
    ):
        return HarmGuard.SEND
    for first, second in zip(words, words[1:], strict=False):
        if (first.rsplit("/", 1)[-1], second) in _CREDENTIAL_PROGRAMS:
            return HarmGuard.CREDENTIAL
    if any(w.rsplit("/", 1)[-1] in _READERS for w in words) and any(
        _CREDENTIAL_PATH.search(w) for w in words
    ):
        return HarmGuard.CREDENTIAL
    return None
