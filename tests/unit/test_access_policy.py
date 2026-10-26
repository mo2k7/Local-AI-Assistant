"""Access modes: the (mode, capability) table and the three Touch ID harm guards."""

from __future__ import annotations

import pytest

from agent_host.contracts.types.agent_environment import (
    AccessMode,
    Capability,
    HarmGuard,
    Verdict,
)
from agent_host.core.access_policy import classify_command_harm, decide

R, E, F = AccessMode.READ_ONLY, AccessMode.EDIT, AccessMode.FULL


@pytest.mark.parametrize(
    ("capability", "expected"),
    [
        (Capability.VM_ANYTHING, (Verdict.ALLOW, Verdict.ALLOW, Verdict.ALLOW)),
        (Capability.FOLDERS_WRITE, (Verdict.REFUSE, Verdict.ALLOW, Verdict.ALLOW)),
        (Capability.OUTSIDE_FOLDERS, (Verdict.REFUSE, Verdict.REFUSE, Verdict.ALLOW)),
        (Capability.HOST_ADMIN, (Verdict.REFUSE, Verdict.REFUSE, Verdict.ALLOW)),
        (Capability.NETWORK_DOWNLOAD, (Verdict.ALLOW, Verdict.ALLOW, Verdict.ALLOW)),
        (Capability.NETWORK_UPLOAD, (Verdict.ASK, Verdict.ASK, Verdict.ALLOW)),
        (Capability.CREDENTIAL_USE, (Verdict.REFUSE, Verdict.ASK, Verdict.ALLOW)),
        (Capability.HOST_ACTION, (Verdict.REFUSE, Verdict.ALLOW, Verdict.ALLOW)),
        (Capability.LOCAL_SERVICE, (Verdict.REFUSE, Verdict.ASK, Verdict.ALLOW)),
        (Capability.SCREEN_READ, (Verdict.ALLOW, Verdict.ALLOW, Verdict.ALLOW)),
        (Capability.SCREEN_ANY_APP, (Verdict.REFUSE, Verdict.REFUSE, Verdict.ALLOW)),
    ],
)
def test_table(capability: Capability, expected: tuple[Verdict, Verdict, Verdict]) -> None:
    assert tuple(decide(m, capability).verdict for m in (R, E, F)) == expected


def test_every_capability_has_a_row() -> None:
    for capability in Capability:
        for mode in AccessMode:
            decide(mode, capability)


def test_refusal_names_the_mode_needed() -> None:
    assert "Full Access" in decide(E, Capability.HOST_ADMIN).reason
    assert "Edit Approved Files" in decide(R, Capability.FOLDERS_WRITE).reason


@pytest.mark.parametrize("guard", list(HarmGuard))
def test_guards_ask_touch_id_even_in_full_access(guard: HarmGuard) -> None:
    decision = decide(F, Capability.HOST_COMMAND, guard)
    assert decision.verdict is Verdict.TOUCH_ID
    assert decision.guard is guard


def test_guard_never_lifts_a_refusal() -> None:
    assert decide(R, Capability.HOST_COMMAND, HarmGuard.SEND).verdict is Verdict.REFUSE


@pytest.mark.parametrize(
    ("command", "guard"),
    [
        ("security find-generic-password -s github -w", HarmGuard.CREDENTIAL),
        ("cat ~/.ssh/id_ed25519", HarmGuard.CREDENTIAL),
        ("cp /Users/me/.aws/credentials /tmp/x", HarmGuard.CREDENTIAL),
        ("gh auth token", HarmGuard.CREDENTIAL),
        ("echo hi | mail -s hello boss@example.com", HarmGuard.SEND),
        ("""osascript -e 'tell application "Messages" to send "hi" to buddy "Sam"'""",
         HarmGuard.SEND),
        ("curl -X POST https://hooks.slack.com/services/T/B/X -d '{}'", HarmGuard.SEND),
        ("mas purchase 497799835", HarmGuard.PURCHASE),
        ("curl https://api.stripe.com/v1/payment_intents -d amount=500", HarmGuard.PURCHASE),
    ],
)
def test_harm_detection(command: str, guard: HarmGuard) -> None:
    assert classify_command_harm(command) is guard


@pytest.mark.parametrize(
    "command",
    ["ls -la", "git push origin main", "npm run build", "cat README.md",
     "curl https://example.com", "ssh-keygen -l -f key.pub", "echo mail"],
)
def test_ordinary_commands_trip_nothing(command: str) -> None:
    assert classify_command_harm(command) is None


def test_argv_form_and_bad_quoting() -> None:
    assert classify_command_harm(["security", "dump-keychain"]) is HarmGuard.CREDENTIAL
    assert classify_command_harm("echo 'unterminated") is None
