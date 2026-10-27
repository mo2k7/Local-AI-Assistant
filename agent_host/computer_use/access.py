"""How the owner's access mode for the chat's workspace shapes computer use (agent
environment, Phase E2; spec: "Full Access is unrestricted, except Touch ID guards for
purchases, sending email/messages and credentials, applied everywhere").

- No mode chosen (or the run isn't bound to a workspace): today's rules, unchanged.
- Read Only: the agent only looks (reads text, waits, plans); every input is refused.
- Edit: today's rules (the owner-approved apps and every guard card).
- Full: the guard cards are skipped, except purchase, send/submit and credential, which
  always ask with Touch ID or the login password, and the SHELL card: the app runs a
  computer-use command only with the exact bytes and rights the owner approved on screen
  (Ruling 75), so that card stays in every mode.

The session asks for the mode before every act, so a tightened mode applies at once.
"""

from __future__ import annotations

from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.guard import OWNER_AUTH_CATEGORIES, GuardCategory, GuardVerdict
from agent_host.contracts.types.agent_environment import AccessMode

#: The guards Full Access keeps, always with owner authentication.
FULL_ACCESS_GUARDED = frozenset(
    {GuardCategory.PURCHASE, GuardCategory.SEND_SUBMIT, GuardCategory.CREDENTIAL}
)
#: Cards Full Access still shows: the three guards, and the shell latch card.
FULL_ACCESS_CARDED = FULL_ACCESS_GUARDED | {GuardCategory.SHELL}
#: What Read Only lets the agent do: look, wait and keep its own notes.
LOOK_ONLY_ACTIONS = frozenset(
    {"read_text", "wait", "observe", "done", "ask_user", "set_plan", "remember", "recall",
     "complete_step"}
)

READ_ONLY_REFUSAL = (
    "Not done: this workspace is Read Only, so the agent may only look at the screen. "
    "Ask the owner to choose Edit or Full Access for it, or use ask_user."
)


def access_refusal(mode: AccessMode | None, action: PlannedAction) -> str | None:
    """Why the mode refuses ``action`` before any guard (None: the mode allows it)."""
    if mode is AccessMode.READ_ONLY and action.name not in LOOK_ONLY_ACTIONS:
        return READ_ONLY_REFUSAL
    return None


def full_access_skips(mode: AccessMode | None, verdict: GuardVerdict) -> bool:
    """Whether Full Access acts on ``verdict`` without its card (still audited)."""
    return mode is AccessMode.FULL and verdict.category not in FULL_ACCESS_CARDED


def card_needs_owner_auth(mode: AccessMode | None, verdict: GuardVerdict) -> bool:
    """Whether the card asks for Touch ID: the usual categories, plus all three guards in
    Full (a send is otherwise a plain click card). Never lower than the usual rule."""
    return verdict.category in OWNER_AUTH_CATEGORIES or (
        mode is AccessMode.FULL and verdict.category in FULL_ACCESS_GUARDED
    )
