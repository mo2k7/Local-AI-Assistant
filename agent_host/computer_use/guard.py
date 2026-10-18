# agent_host/computer_use/guard.py
"""The Guard: a deterministic classifier that stops destructive actions for the owner.

``Guard.check`` looks at a validated ``PlannedAction`` and its resolved target in the
``ScreenState`` the model saw (role, label, app, URL, command) and returns a
``GuardVerdict`` when the action must not run without the owner's OK. It is pure string
and geometry logic: no model call, no I/O, the same answer every time.

Target resolution (Ruling 12): ``element_id`` resolves to that element; a point resolves
to the smallest element whose frame contains it; no target resolves to the focused
element (that is where typed text and key presses go). Typing whose receiving field is
secure, looks like a credential field, or cannot be determined is a CREDENTIAL guard,
which can only ever be allowed once. A drag destination is resolved the same way; a drop
point with no element under it fails closed (DELETE: it may be the Trash).

Terminals fail closed: in a terminal app (or a code editor's integrated terminal) every
key press except pure navigation, and any typed control character, is SHELL.

The Guard also keeps the owner's decisions for the session:

* ``deny`` / ``timeout``: the same category on the same target stays denied
  (``is_denied``), so the agent must re-plan instead of re-proposing it.
* ``task``: the same category on the same target is pre-allowed for the rest of the task
  (``is_preallowed``); refused for SHELL, PURCHASE, CREDENTIAL and DELETE.
* ``once``: allows exactly that one action; nothing is remembered.

"Same target" is ``target_key``: ``category|scope|role|label`` where scope is the URL host
for web pages and the bundle id otherwise, and the label is case-folded, so a target
re-perceived with a new id or a moved frame is still the same target.

Card text (``GuardVerdict.what``) is built from untrusted strings (the command, labels,
app name, host), so every invisible or reordering character in them is shown escaped and
any shortening is marked explicitly; it can never hide part of what is being approved.

Ring rule: standard library plus ``actions`` / ``screen_state`` only.
"""

import re
import unicodedata
from collections.abc import Iterable
from dataclasses import dataclass
from enum import StrEnum
from typing import Literal
from urllib.parse import urlsplit

from agent_host.computer_use.actions import PlannedAction
from agent_host.computer_use.screen_state import Element, ScreenState


class GuardCategory(StrEnum):
    """Guard categories; values are the protocol's ``guard.category`` spellings (C8)."""

    DELETE = "delete"
    SEND_SUBMIT = "send_submit"
    PURCHASE = "purchase"
    SHELL = "shell"
    SETTINGS = "settings"
    DISCARD_UNSAVED = "discard_unsaved"
    PERMISSION = "permission"
    CREDENTIAL = "credential"


#: Categories for which "Allow for this task" is never offered (spec §8a).
NO_TASK_SCOPE = frozenset(
    {GuardCategory.SHELL, GuardCategory.PURCHASE, GuardCategory.CREDENTIAL, GuardCategory.DELETE}
)

#: When an action matches several categories, the first in this order wins: the
#: categories that can only be allowed once come first.
_SEVERITY = (
    GuardCategory.CREDENTIAL,
    GuardCategory.SHELL,
    GuardCategory.PURCHASE,
    GuardCategory.DELETE,
    GuardCategory.DISCARD_UNSAVED,
    GuardCategory.PERMISSION,
    GuardCategory.SETTINGS,
    GuardCategory.SEND_SUBMIT,
)

Decision = Literal["deny", "timeout", "once", "task"]
_DECISIONS = frozenset({"deny", "timeout", "once", "task"})


@dataclass(frozen=True)
class GuardVerdict:
    """Why an action needs the owner's OK.

    ``what`` is the card text, with invisible characters shown escaped and any shortening
    marked ``… (+N more chars)``. ``full_what`` is the same text never shortened (it
    defaults to ``what``). ``frame`` is the target to outline, if any.
    """

    category: GuardCategory
    what: str
    why: str
    target_key: str
    allow_for_task_permitted: bool
    frame: tuple[float, float, float, float] | None = None
    full_what: str = ""

    def __post_init__(self) -> None:
        if not self.full_what:
            object.__setattr__(self, "full_what", self.what)

    @staticmethod
    def permits_task(category: GuardCategory) -> bool:
        """Whether "Allow for this task" may be offered for ``category``."""
        return category not in NO_TASK_SCOPE

    @property
    def buttons(self) -> tuple[str, ...]:
        """The guard card's buttons in display order (protocol C8)."""
        base = ("deny", "show_first", "once")
        return (*base, "task") if self.allow_for_task_permitted else base


# --- vocabulary -----------------------------------------------------------------------


def _words(*patterns: str) -> re.Pattern[str]:
    return re.compile(r"\b(?:" + "|".join(patterns) + r")\b")


_SUBMIT_WORDS = _words(
    "submit", "send", "post", "publish", "search", "go", "log ?in", "sign ?in", "sign ?up",
    "register", "next", "continue", "save", "apply", "confirm", "reply", "tweet",
)
_DELETE_WORDS = _words("delete", "remove", "trash", "erase", "uninstall")
#: Drop targets that delete what is dropped on them.
_DROP_DELETE_WORDS = _words("delete", "remove", "trash", "erase", "uninstall", "bin")
_DISCARD_WORDS = _words("discard", "don't save", "revert", "without saving")
_PURCHASE_WORDS = _words("buy", "pay", "purchase", "order", "checkout", "check out", "subscribe")
_PERMISSION_WORDS = _words("allow", "grant")
_REFUSE_PERMISSION_WORDS = _words("don't allow", "deny", "not now")
_CREDENTIAL_WORDS = _words(
    "password", "passcode", "passphrase", "passwd", "pin", "card", "cvv", "cvc", "ssn",
    "social security", "security code", "verification code", "one-time code", "otp",
)
#: Text in a dialog that makes its confirming button destructive.
_DESTRUCTIVE_DIALOG_TEXT = re.compile(
    r"delet|remov|trash|eras|discard|permanent|can't (?:be )?undo|cannot be undone"
    r"|can't be undone|won't be able to (?:undo|recover)"
)
#: Buttons that back out of a dialog (safe to press).
_BACK_OUT_WORDS = _words("cancel", "close", "keep", "no", "back", "not now", "later", "don't")

_TEXT_ENTRY_ROLES = frozenset(
    {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"}
)
_MULTILINE_ROLES = frozenset({"AXTextArea"})
#: Roles that only show content or open a menu: clicking them never commits anything.
_CONTENT_ROLES = frozenset(
    {
        "AXMenuBarItem", "AXRow", "AXCell", "AXStaticText", "AXImage", "AXColumn",
        "AXOutline", "AXTable", "AXList", "AXHeading", "AXWindow", "AXWebArea",
        "AXScrollArea", "AXSheet", "AXBrowser",
    }
)
#: Command roles: their label says what pressing them does, whatever its length.
_COMMAND_ROLES = frozenset(
    {
        "AXButton", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXMenuButton",
        "AXPopUpButton",
    }
)
#: Links and generic clickable elements count only with a short, command-like label
#: (a headline or a file name mentioning "order" is not a purchase).
_MAX_GENERIC_LABEL_WORDS = 4
_SECURE = "AXSecureTextField"
_DIALOG_ROLES = frozenset({"AXSheet"})
_DIALOG_SUBROLES = frozenset({"AXDialog", "AXSystemDialog"})

_SETTINGS_BUNDLES = frozenset({"com.apple.systempreferences", "com.apple.settings"})
_SETTINGS_APP_NAMES = frozenset({"system settings", "system preferences", "settings"})
_CREDENTIAL_BUNDLES = frozenset(
    {"com.apple.securityagent", "com.apple.keychainaccess", "com.apple.passwords"}
)
_TERMINAL_BUNDLES = frozenset(
    {
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "dev.warp.warp",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "io.alacritty",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty",
    }
)
#: Code editors whose integrated terminal (a focused element labelled "Terminal ...")
#: runs commands like a terminal app.
_EDITOR_BUNDLES = frozenset(
    {
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92",  # Cursor
        "com.vscodium",
        "com.exafunction.windsurf",
    }
)
#: Native chat apps whose message box sends on Return.
_CHAT_BUNDLES = frozenset(
    {
        "com.tinyspeck.slackmacgap",
        "com.apple.mobilesms",
        "com.hnc.discord",
        "ru.keepcoder.telegram",
        "net.whatsapp.whatsapp",
        "desktop.whatsapp",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.facebook.archon",
        "com.openai.chat",
        "com.anthropic.claudefordesktop",
    }
)

#: The only keys a terminal may receive without a SHELL guard (fail closed).
_TERMINAL_NAVIGATION_KEYS = frozenset(
    {
        "up", "down", "left", "right", "pageup", "pagedown", "page_up", "page_down",
        "home", "end", "tab", "escape", "esc",
    }
)
_TERMINAL_SAFE_COMBOS = frozenset({"cmd+c", "cmd+a"})

_RETURN_KEYS = frozenset({"return", "enter", "kp_enter", "keypad_enter"})
_DELETE_KEYS = frozenset({"delete", "backspace", "forwarddelete", "forward_delete"})
_ACTIVATE_KEYS = frozenset({"space"})
_MODIFIER_ALIASES = {"command": "cmd", "control": "ctrl", "opt": "option", "alt": "option"}
_SUBMIT_MODIFIERS = frozenset({"cmd", "ctrl"})

_WHY = {
    GuardCategory.DELETE: "Deleting can't be undone from here",
    GuardCategory.SEND_SUBMIT: "Submitting or sending can't be undone from here",
    GuardCategory.PURCHASE: "This may spend money",
    GuardCategory.SHELL: "A shell command can change or delete anything on this Mac",
    GuardCategory.SETTINGS: "This changes system settings",
    GuardCategory.DISCARD_UNSAVED: "Unsaved work would be lost",
    GuardCategory.PERMISSION: "This grants an app or site access it doesn't have yet",
    GuardCategory.CREDENTIAL: "This enters a password, card number or other credential",
}
_WHY_UNKNOWN_FIELD = (
    "The field that would receive the text could not be identified, so it is treated as "
    "a credential field"
)
_WHY_UNKNOWN_DROP = (
    "Nothing identifiable is under the drop point (it may be the Trash), so it is treated "
    "as a delete"
)
_MAX_LABEL_IN_TEXT = 80
_MAX_COMMAND_IN_TEXT = 500

#: Unicode categories that are invisible or reorder text: control, format (bidi
#: overrides/isolates, zero-width), surrogate, private-use, unassigned, line/paragraph
#: separators. Always escaped on the card, removed before word matching.
_INVISIBLE_CATEGORIES = frozenset({"Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp"})
_NAMED_ESCAPES = {"\n": "\\n", "\r": "\\r", "\t": "\\t"}


def _norm(text: str) -> str:
    """For matching: case-folded, straight apostrophes, single spaces, no ellipsis, and
    invisible characters removed (a zero-width space cannot split "delete")."""
    text = text.replace("’", "'").replace("‘", "'").replace("…", " ")
    text = "".join(
        " " if ch.isspace() else ch
        for ch in text
        if ch.isspace() or unicodedata.category(ch) not in _INVISIBLE_CATEGORIES
    )
    return " ".join(text.lower().split())


def _escape_char(ch: str) -> str:
    if ch in _NAMED_ESCAPES:
        return _NAMED_ESCAPES[ch]
    category = unicodedata.category(ch)
    if category in _INVISIBLE_CATEGORIES or (category == "Zs" and ch != " "):
        code = ord(ch)
        if code <= 0xFF:
            return f"\\x{code:02x}"
        if code <= 0xFFFF:
            return f"\\u{code:04x}"
        return f"\\U{code:08x}"
    return ch


def _visible(text: str, limit: int | None = None) -> str:
    """``text`` for the guard card, on one line with nothing hidden.

    Control, bidi, zero-width and unusual space characters are escaped (``\\n``,
    ``\\u202e``, ``\\x1b``, ...). With ``limit``, at most that many source characters are
    shown and the rest is replaced by an explicit ``… (+N more chars)`` marker.
    """
    if limit is not None and len(text) > limit:
        hidden = len(text) - limit
        return "".join(_escape_char(ch) for ch in text[:limit]) + f"… (+{hidden} more chars)"
    return "".join(_escape_char(ch) for ch in text)


def _has_control(text: str) -> bool:
    """Any control or line/paragraph-separator character (a terminal may run on it)."""
    return any(unicodedata.category(ch) in ("Cc", "Zl", "Zp") for ch in text)


# --- the guard ------------------------------------------------------------------------


class Guard:
    """Classifies actions and remembers the owner's guard decisions for one session."""

    def __init__(self) -> None:
        self._denied: set[str] = set()
        self._task_allowed: set[str] = set()

    def check(self, action: PlannedAction, state: ScreenState) -> GuardVerdict | None:
        """The verdict for ``action`` on ``state``, or ``None`` if it needs no OK."""
        return _Classifier(action, state).verdict()

    def record(self, verdict: GuardVerdict, decision: Decision) -> None:
        """Remember the owner's decision; the latest decision for a target wins.

        Raises ``ValueError`` for an unknown decision, or for ``"task"`` when the verdict
        does not permit "Allow for this task".
        """
        if decision not in _DECISIONS:
            raise ValueError(f"unknown guard decision {decision!r}")
        key = verdict.target_key
        if decision in ("deny", "timeout"):
            self._denied.add(key)
            self._task_allowed.discard(key)
        elif decision == "task":
            if not verdict.allow_for_task_permitted:
                raise ValueError(
                    f"'Allow for this task' is not offered for {verdict.category.value}"
                )
            self._task_allowed.add(key)
            self._denied.discard(key)

    def is_denied(self, verdict: GuardVerdict) -> bool:
        """Whether this category on this target was denied (or timed out) this session."""
        return verdict.target_key in self._denied

    def is_preallowed(self, verdict: GuardVerdict) -> bool:
        """Whether the owner allowed this category on this target for the task."""
        return verdict.allow_for_task_permitted and verdict.target_key in self._task_allowed


def _smallest(elements: Iterable[Element]) -> Element | None:
    best: Element | None = None
    for el in elements:
        if best is None or el.frame[2] * el.frame[3] < best.frame[2] * best.frame[3]:
            best = el
    return best


def _contains(frame: tuple[float, float, float, float], x: float, y: float) -> bool:
    fx, fy, fw, fh = frame
    return fx <= x <= fx + fw and fy <= y <= fy + fh


def _inside(inner: tuple[float, float, float, float], outer: tuple[float, ...]) -> bool:
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return ox <= ix and oy <= iy and ix + iw <= ox + ow and iy + ih <= oy + oh


def _is_secure(el: Element) -> bool:
    return el.secure or _SECURE in (el.role, el.subrole)


def _is_text_entry(el: Element) -> bool:
    return el.role in _TEXT_ENTRY_ROLES or el.subrole in _TEXT_ENTRY_ROLES


def _is_single_line(el: Element) -> bool:
    return _is_text_entry(el) and el.role not in _MULTILINE_ROLES


class _Classifier:
    """One ``check``: resolves the target, collects matching categories, builds the verdict."""

    def __init__(self, action: PlannedAction, state: ScreenState) -> None:
        self.action = action
        self.state = state
        self.args = action.args
        self.bundle = state.bundle_id.lower()
        self.host = self._host(state.url)
        self.point = self._point("x", "y")
        self.target = self._resolve()
        self.to_point = self._point("to_x", "to_y")
        self.destination = self._resolve_destination()

    # -- target ------------------------------------------------------------------------

    @staticmethod
    def _host(url: str) -> str:
        if not url:
            return ""
        try:
            return (urlsplit(url).hostname or "").lower()
        except ValueError:
            return ""

    def _point(self, kx: str, ky: str) -> tuple[float, float] | None:
        if kx in self.args and ky in self.args:
            return (float(self.args[kx]), float(self.args[ky]))
        return None

    def _hit(self, point: tuple[float, float]) -> Element | None:
        """The smallest element whose frame contains ``point``."""
        x, y = point
        return _smallest(el for el in self.state.elements if _contains(el.frame, x, y))

    def _resolve(self) -> Element | None:
        if "element_id" in self.args:
            return self.state.element(self.args["element_id"])
        if self.point is not None:
            return self._hit(self.point)
        return _smallest(el for el in self.state.elements if el.focused)

    def _resolve_destination(self) -> Element | None:
        if "to_element_id" in self.args:
            return self.state.element(self.args["to_element_id"])
        if self.to_point is not None:
            return self._hit(self.to_point)
        return None

    # -- classification ----------------------------------------------------------------

    def verdict(self) -> GuardVerdict | None:
        handler = getattr(self, f"_classify_{self.action.name}", None)
        found: set[GuardCategory] = set(handler()) if handler else set()
        if not found:
            return None
        category = next(c for c in _SEVERITY if c in found)
        return GuardVerdict(
            category=category,
            what=self._what(),
            why=self._why(category),
            target_key=self._target_key(category),
            allow_for_task_permitted=GuardVerdict.permits_task(category),
            frame=self._frame(),
            full_what=self._what(full=True),
        )

    def _in_settings(self) -> bool:
        return self.bundle in _SETTINGS_BUNDLES

    def _in_credential_app(self) -> bool:
        return self.bundle in _CREDENTIAL_BUNDLES

    def _in_terminal(self, el: Element | None) -> bool:
        """A terminal app, or a code editor whose integrated terminal is ``el``."""
        if self.bundle in _TERMINAL_BUNDLES:
            return True
        return (
            self.bundle in _EDITOR_BUNDLES
            and el is not None
            and _norm(el.label).startswith("terminal")
        )

    def _sends_on_return(self, el: Element) -> bool:
        """Whether Return in ``el`` submits: single-line fields, any web field, chat apps."""
        return _is_single_line(el) or bool(self.host) or self.bundle in _CHAT_BUNDLES

    def _label_categories(self, el: Element) -> set[GuardCategory]:
        """Categories implied by activating ``el`` (a click, or Space/Return on it)."""
        found: set[GuardCategory] = set()
        if _is_text_entry(el) or el.role in _CONTENT_ROLES:
            return found  # focusing a field, opening a menu or selecting a row commits nothing
        label = _norm(el.label)
        if el.role not in _COMMAND_ROLES and len(label.split()) > _MAX_GENERIC_LABEL_WORDS:
            return found
        if _PURCHASE_WORDS.search(label):
            found.add(GuardCategory.PURCHASE)
        if _DELETE_WORDS.search(label):
            found.add(GuardCategory.DELETE)
        if _DISCARD_WORDS.search(label):
            found.add(GuardCategory.DISCARD_UNSAVED)
        if _PERMISSION_WORDS.search(label) and not _REFUSE_PERMISSION_WORDS.search(label):
            found.add(GuardCategory.PERMISSION)
        if _SUBMIT_WORDS.search(label) and not _DISCARD_WORDS.search(label):
            found.add(GuardCategory.SEND_SUBMIT)
        if el.role == "AXButton" and self._in_destructive_dialog(el) and not (
            _BACK_OUT_WORDS.search(label)
        ):
            found.add(GuardCategory.DELETE)  # unknown dialog button: err toward guarding
        return found

    def _in_destructive_dialog(self, button: Element) -> bool:
        dialogs = [
            el
            for el in self.state.elements
            if (el.role in _DIALOG_ROLES or el.subrole in _DIALOG_SUBROLES)
            and _inside(button.frame, el.frame)
        ]
        for dialog in dialogs:
            texts = [
                _norm(f"{el.label} {el.value}")
                for el in self.state.elements
                if el.id != button.id and _inside(el.frame, dialog.frame)
            ]
            if any(_DESTRUCTIVE_DIALOG_TEXT.search(text) for text in texts):
                return True
        return False

    def _environment(self) -> set[GuardCategory]:
        found: set[GuardCategory] = set()
        if self._in_settings():
            found.add(GuardCategory.SETTINGS)
        if self._in_credential_app():
            found.add(GuardCategory.CREDENTIAL)
        return found

    def _classify_click(self) -> set[GuardCategory]:
        found = self._environment()
        if self.target is not None:
            found |= self._label_categories(self.target)
        return found

    _classify_double_click = _classify_click

    def _typing_receiver_known(self) -> bool:
        return self.target is not None and _is_text_entry(self.target)

    def _classify_type_text(self) -> set[GuardCategory]:
        found = self._environment()
        target = self.target
        if target is None or not self._typing_receiver_known():
            found.add(GuardCategory.CREDENTIAL)
            return found
        if _is_secure(target) or _CREDENTIAL_WORDS.search(_norm(target.label)):
            found.add(GuardCategory.CREDENTIAL)
        text = str(self.args.get("text", ""))
        if self._in_terminal(target):
            if _has_control(text):
                found.add(GuardCategory.SHELL)  # any control character may run the command
        elif ("\n" in text or "\r" in text) and self._sends_on_return(target):
            found.add(GuardCategory.SEND_SUBMIT)
        return found

    @staticmethod
    def _terminal_navigation(key: str, modifiers: set[str]) -> bool:
        if "+".join([*sorted(modifiers), key]) in _TERMINAL_SAFE_COMBOS:
            return True
        return key in _TERMINAL_NAVIGATION_KEYS and modifiers <= {"shift"}

    def _classify_key(self) -> set[GuardCategory]:
        found = self._environment()
        parts = str(self.args.get("combo", "")).split("+")
        key = parts[-1]
        modifiers = {_MODIFIER_ALIASES.get(m, m) for m in parts[:-1]}
        focused = self.target
        if self._in_terminal(focused) and not self._terminal_navigation(key, modifiers):
            found.add(GuardCategory.SHELL)  # fail closed: ctrl+m, ctrl+j, paste, ... can run
        if key in _RETURN_KEYS:
            if focused is None or modifiers & _SUBMIT_MODIFIERS or self._sends_on_return(focused):
                found.add(GuardCategory.SEND_SUBMIT)
            if focused is not None:
                found |= self._label_categories(focused)
        elif key in _ACTIVATE_KEYS and focused is not None:
            found |= self._label_categories(focused)
        elif key in _DELETE_KEYS and "cmd" in modifiers:
            found.add(GuardCategory.DELETE)  # cmd+delete moves the selection to the Trash
        return found

    def _classify_drag(self) -> set[GuardCategory]:
        found = self._environment()
        destination = self.destination
        if destination is None:
            # Nothing under the drop point: it may be the Trash (the Dock is not part of
            # the front app's element map). Fail closed.
            found.add(GuardCategory.DELETE)
        elif _DROP_DELETE_WORDS.search(_norm(destination.label)):
            found.add(GuardCategory.DELETE)
        return found

    def _classify_run_shell(self) -> set[GuardCategory]:
        return {GuardCategory.SHELL}

    def _classify_open_app(self) -> set[GuardCategory]:
        name = _norm(str(self.args.get("name", "")))
        return {GuardCategory.SETTINGS} if name in _SETTINGS_APP_NAMES else set()

    # -- verdict text ------------------------------------------------------------------

    def _where(self, limit: int | None) -> str:
        app = _visible(self.state.app_name, limit)
        where = f" in {app}" if app else ""
        return f"{where} ({_visible(self.host, limit)})" if self.host else where

    @staticmethod
    def _describe(el: Element, limit: int | None) -> str:
        label = _visible(el.label, limit)
        return f'"{label}"' if label else _visible(el.role, limit) or "the element"

    @staticmethod
    def _at(point: tuple[float, float] | None) -> str:
        x, y = point or (0.0, 0.0)
        return f"the point ({x:g}, {y:g})"

    def _what(self, *, full: bool = False) -> str:
        """Card text; ``full`` disables shortening (never the escaping)."""
        name, args, target = self.action.name, self.args, self.target
        label_limit = None if full else _MAX_LABEL_IN_TEXT
        where = self._where(label_limit)
        if name == "run_shell":
            command = _visible(args["command"], None if full else _MAX_COMMAND_IN_TEXT)
            return f"Run shell command: {command}"
        if name == "open_app":
            return f"Open {_visible(str(args['name']), label_limit)}"
        if name in ("click", "double_click"):
            verb = "Click" if name == "click" else "Double-click"
            if target is not None:
                return f"{verb} {self._describe(target, label_limit)}{where}"
            x, y = self.point or (0.0, 0.0)
            return f"{verb} at ({x:g}, {y:g}){where}"
        if name == "type_text":
            if target is None or not self._typing_receiver_known():
                return f"Type text into a field that could not be identified{where}"
            secure = " (a password field)" if _is_secure(target) else ""
            return f"Type into {self._describe(target, label_limit)}{secure}{where}"
        if name == "key":
            into = f" in {self._describe(target, label_limit)}" if target is not None else ""
            return f"Press {_visible(str(args['combo']), label_limit)}{into}{where}"
        if name == "drag":
            source = (
                self._describe(target, label_limit) if target is not None else self._at(self.point)
            )
            onto = (
                self._describe(self.destination, label_limit)
                if self.destination is not None
                else self._at(self.to_point)
            )
            return f"Drag {source} onto {onto}{where}"
        return f"{name}{where}"  # pragma: no cover - every guarded action is handled above

    def _why(self, category: GuardCategory) -> str:
        if category is GuardCategory.CREDENTIAL and self.action.name == "type_text" and not (
            self._typing_receiver_known()
        ):
            return _WHY_UNKNOWN_FIELD
        if category is GuardCategory.DELETE and self.action.name == "drag" and (
            self.destination is None
        ):
            return _WHY_UNKNOWN_DROP
        return _WHY[category]

    def _target_key(self, category: GuardCategory) -> str:
        name, args = self.action.name, self.args
        if name == "run_shell":
            return f"{category.value}||run_shell|{args['command']}"
        scope = self.host or self.state.bundle_id
        if name == "open_app":
            return f"{category.value}|{scope}|open_app|{_norm(str(args['name']))}"
        target = self.target
        if name == "drag" and category is GuardCategory.DELETE:
            # Dropping onto the Trash: the drop target is what is being guarded.
            if self.destination is not None:
                target = self.destination
            elif self.to_point is not None:
                x, y = self.to_point
                return f"{category.value}|{scope}|point|{round(x)},{round(y)}"
        if target is not None:
            return f"{category.value}|{scope}|{target.role}|{_norm(target.label)}"
        if name == "key":
            return f"{category.value}|{scope}|key|{args['combo']}"
        if self.point is not None:
            x, y = self.point
            return f"{category.value}|{scope}|point|{round(x)},{round(y)}"
        return f"{category.value}|{scope}|{name}|"

    def _frame(self) -> tuple[float, float, float, float] | None:
        if self.target is not None:
            return self.target.frame
        if self.point is not None:
            return (self.point[0], self.point[1], 0.0, 0.0)
        return None
