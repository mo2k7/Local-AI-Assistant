"""Host-enforced limits for a scope the owner saw in the initial task approval."""

from dataclasses import dataclass
from urllib.parse import urlsplit

from agent_host.contracts.types.computer_scope import TaskScope
from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.guard import GuardCategory, GuardVerdict, _BROWSER_BUNDLES
from agent_host.computer_use.screen_state import ScreenState


@dataclass(frozen=True)
class PermissionDecision:
    allowed: bool
    preapproved: bool = False
    reason: str = ""

    def __post_init__(self) -> None:
        if not self.allowed and not self.reason:
            object.__setattr__(self, "reason", "Outside the owner-approved task scope; nothing was done.")


_BROWSER_NAMES = frozenset(
    {
        "safari",
        "google chrome",
        "chrome",
        "firefox",
        "microsoft edge",
        "brave browser",
        "arc",
        "orion",
        "duckduckgo",
    }
)
_NAVIGATION_KEYS = frozenset(
    {
        "tab",
        "shift+tab",
        "escape",
        "esc",
        "left",
        "right",
        "up",
        "down",
        "pageup",
        "pagedown",
        "home",
        "end",
    }
)


def assess_permission(
    scope: TaskScope,
    action: PlannedAction,
    state: ScreenState,
    verdict: GuardVerdict | None,
) -> PermissionDecision:
    if scope.mode == "standard":
        return PermissionDecision(True)
    denied = PermissionDecision(
        False, reason=f"Outside the owner-approved {scope.mode} scope; nothing was done."
    )
    if action.name in {"done", "ask_user", "wait", "remember", "recall", "set_plan"}:
        return PermissionDecision(True)
    if verdict is not None and verdict.category != GuardCategory.SEND_SUBMIT:
        return denied  # narrow scopes never grant high-risk capabilities
    if scope.mode == "document_edit":
        if action.name == "open_app":
            return PermissionDecision(action.args.get("name") in scope.apps and verdict is None)
        if action.name == "focus_window":
            return PermissionDecision(
                action.args.get("name") in scope.apps
                and action.args.get("title") in scope.windows
                and verdict is None
            )
        if action.name in {"run_shell", "navigate"}:
            return denied
        if (
            state.bundle_id not in scope.apps
            or state.window_title not in scope.windows
            or state.url
        ):
            return denied
        # A send/submit control is not a local edit. Saves through normal native shortcuts
        # retain the regular guard, including unsaved-change and file dialogs.
        return denied if verdict is not None else PermissionDecision(True)
    if action.name == "navigate":
        parts = urlsplit(str(action.args.get("url", "")))
        if (
            parts.scheme not in {"http", "https"}
            or parts.hostname not in scope.hosts
            or parts.username is not None
            or parts.password is not None
            or parts.port not in (None, 80, 443)
        ):
            return denied
        return PermissionDecision(True, preapproved=True)
    if action.name in {"open_app", "focus_window"}:
        name = str(action.args.get("name", "")).lower()
        return PermissionDecision(name in _BROWSER_NAMES or name in _BROWSER_BUNDLES)
    if state.bundle_id.lower() not in _BROWSER_BUNDLES:
        return denied
    target = (
        state.element(action.args["element_id"])
        if "element_id" in action.args
        else next((e for e in state.elements if e.focused), None)
    )
    host = (urlsplit(state.url).hostname or "").lower()
    if host not in scope.hosts:
        return denied
    search = target is not None and target.role == "AXSearchField" and not target.secure
    if action.name == "type_text":
        return PermissionDecision(search and verdict is None)
    if action.name == "key":
        combo = str(action.args.get("combo", ""))
        # A page chooses its own AX roles, so a "search field" may be a comment or
        # post box: submitting it keeps the guard card. Searches can instead
        # navigate to a search URL on an allowed host.
        if search and combo in {"return", "enter", "keypad_enter"}:
            return PermissionDecision(True)
        return PermissionDecision(combo in _NAVIGATION_KEYS and verdict is None)
    if action.name in {"scroll", "read_text", "select_text"}:
        return PermissionDecision(verdict is None)
    if action.name == "click":
        # A link's label is not its destination. With no native URL provenance,
        # navigate to an explicitly allowed URL instead of granting an opaque click.
        if target is not None and target.role == "AXSearchField" and not target.secure:
            return PermissionDecision(verdict is None)
        if target is not None and target.role == "AXLink" and verdict is None:
            try:
                destination = urlsplit(target.value)
                allowed = (
                    destination.scheme in {"http", "https"}
                    and destination.hostname in scope.hosts
                    and not destination.username
                    and not destination.password
                    and destination.port in (None, 80, 443)
                )
            except ValueError:
                allowed = False
            return PermissionDecision(allowed)
        return denied
    return denied
