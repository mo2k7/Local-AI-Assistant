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
    "ok", "done", "create", "share", "invite", "upload", "transfer", "withdraw", "accept",
    "comment",
)
_BIN_PHRASES = (r"empty (?:the )?bin", r"move (?:it |them )?to (?:the )?bin")
_DELETE_WORDS = _words(r"delet\w*", "remove", "trash", "erase", "uninstall", *_BIN_PHRASES)
#: Drop targets that delete what is dropped on them ("Deleted Items", "Bin", ...).
_DROP_DELETE_WORDS = _words(r"delet\w*", "remove", "trash", "erase", "uninstall", "bin")
_DISCARD_WORDS = _words("discard", "don't save", "revert", "without saving")
_PURCHASE_WORDS = _words(
    "buy", "pay", "purchase", "order", "checkout", "check out", "subscribe", "donate",
    "upgrade", "trial", "rent", "book now", "reserve", "pre ?order", "place (?:a )?bid",
    "bid now",
)
#: Store buttons that buy or install (only in these apps, only on buttons).
_STORE_PURCHASE_WORDS = {
    "com.apple.appstore": _words("get", "install"),
    "com.apple.installer": _words("install"),
}
_CURRENCY_SYMBOLS = re.escape("$" + "".join(chr(c) for c in (0x20AC, 0x00A3, 0x00A5)))
_CURRENCY_CODES = r"(?:aed|usd|eur|gbp|sar)"
#: A price: a currency symbol or code next to digits ("$4.99", "4,99 EUR", "AED 120").
_PRICE = re.compile(
    rf"[{_CURRENCY_SYMBOLS}]\s?\d|\d\s?[{_CURRENCY_SYMBOLS}]"
    rf"|\b{_CURRENCY_CODES}\s?\d|\d\s?{_CURRENCY_CODES}\b"
)
#: A bare amount ("9.99"): a price only alone on a short command label.
_BARE_AMOUNT = re.compile(r"\d[.,]\d{2}\b")
_MAX_PRICE_LABEL_WORDS = 3
_PERMISSION_WORDS = _words("allow", "grant")
_REFUSE_PERMISSION_WORDS = _words("don't allow", "deny", "not now")
_CREDENTIAL_WORDS = _words(
    "password", "passcode", "passphrase", "passwd", "pin", "card", "cvv", "cvc", "ssn",
    "social security", "security code", "verification code", "one ?time code", "otp",
    "api ?key", "secret", "token", "recovery phrase", "seed phrase", "private key",
    "account number", "routing number", "iban", "2fa", "authentication code",
)
#: Text in a dialog that makes its confirming button destructive.
_DESTRUCTIVE_DIALOG_TEXT = re.compile(
    r"delet|remov|trash|eras|discard|permanent|can't (?:be )?undo|cannot be undone"
    r"|can't be undone|won't be able to (?:undo|recover)"
    r"|\breplac|\boverwrit|\bclear\b|\breset\b"
)
#: Buttons that destroy data when they sit in any dialog (I6).
_DIALOG_DELETE_WORDS = _words("clear", "reset", "replace", "overwrite")
#: Buttons that back out of a dialog (safe to press).
_BACK_OUT_WORDS = _words("cancel", "close", "keep", "no", "back", "not now", "later", "don't")

_TEXT_ENTRY_ROLES = frozenset(
    {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"}
)
_MULTILINE_ROLES = frozenset({"AXTextArea"})
#: Containers: their label is a title (window, page, list). They are not part of the
#: enclosing-element walk, and a drop onto one is not a specific drop target.
_CONTAINER_ROLES = frozenset(
    {
        "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXSheet", "AXBrowser",
        "AXTable", "AXOutline", "AXList", "AXApplication", "AXTabGroup",
    }
)
#: A drop onto one of these is not a specific drop target (fail closed).
_DROP_CONTAINER_ROLES = _CONTAINER_ROLES | {"AXGroup"}
#: How much larger than the dragged item a drop target may be and still be specific.
_MAX_DROP_AREA_RATIO = 16.0
#: Elements a click activates. A click on anything else (text, image, generic group)
#: is also classified by the enclosing elements up to the first actionable one.
_ACTIONABLE_ROLES = frozenset(
    {
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuButton", "AXCell", "AXRow", "AXOutlineRow", "AXListItem",
        "AXDisclosureTriangle", "AXSwitch",
    }
)
#: Command roles: submit words count whatever the label's length.
_COMMAND_ROLES = frozenset(
    {
        "AXButton", "AXMenuItem", "AXMenuBarItem", "AXCheckBox", "AXRadioButton",
        "AXMenuButton", "AXPopUpButton",
    }
)
#: Selecting content (R26): rows, cells, outline rows and list items. Their label is the
#: content (a file name, a mail subject), so it never triggers the word rules.
_SELECTION_ROLES = frozenset({"AXRow", "AXCell", "AXOutlineRow", "AXListItem", "AXColumn"})
_SELECTION_SUBROLES = frozenset({"AXOutlineRow", "AXTableRow"})
#: Static content (R26): counts only through an enclosing command element.
_STATIC_ROLES = frozenset({"AXStaticText", "AXHeading"})
#: Other roles count submit words only with a short, command-like label ("Read the post
#: about our next release" is not a submit button). Delete/purchase/discard/permission
#: words always count, whatever the length (fail closed).
_MAX_GENERIC_SUBMIT_WORDS = 4
_SECURE = "AXSecureTextField"
_DIALOG_ROLES = frozenset({"AXSheet", "AXDialog"})
#: Selection roles are word-exempt only inside one of these (R26').
_LIST_CONTAINER_ROLES = frozenset({"AXTable", "AXOutline", "AXList"})
#: Targets that say nothing about what a click does, so the intent is evidence (I4).
_OPAQUE_ROLES = frozenset({"AXWindow", "AXWebArea", "AXScrollArea"})
#: Opening one of these runs code (I3).
_EXECUTABLE_NAME = re.compile(
    r"\.(?:command|sh|tool|app|pkg|mpkg|terminal|workflow|scpt|applescript)$"
)
_OPEN_KEYS = frozenset({"cmd+o", "cmd+down"})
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
        "co.zeit.hyper",
        "org.tabby",
        "com.raphaelamorim.rio",
        "dev.commandline.waveterm",
        "dev.zed.zed",
        "dev.zed.zed-preview",
        # Script runners: what is typed is a script, and cmd+r runs it (I2).
        "com.apple.scripteditor2",
        "com.apple.automator",
    }
)
#: Web browsers: only in these is ``ScreenState.url`` the page a navigate leaves (R52).
_BROWSER_BUNDLES = frozenset(
    {
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.canary",
        "org.chromium.chromium",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "company.thebrowser.browser",  # Arc
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "com.kagi.kagimacos",  # Orion
        "app.zen-browser.zen",
        "com.duckduckgo.macos.browser",
    }
)
#: Apps whose "Run" button runs a script.
_SCRIPT_BUNDLES = frozenset({"com.apple.scripteditor2", "com.apple.automator"})
_RUN_WORDS = _words("run")
#: Code editors whose integrated terminal (a focused element labelled "Terminal ...")
#: runs commands like a terminal app.
_EDITOR_BUNDLES = frozenset(
    {
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92",  # Cursor
        "com.vscodium",
        "com.exafunction.windsurf",
        "com.google.android.studio",
    }
)
#: Editor families matched by bundle-id prefix (every JetBrains IDE).
_EDITOR_BUNDLE_PREFIXES = ("com.jetbrains.",)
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
#: cmd+<these> in a dialog edit text; they never press a dialog button.
_DIALOG_SAFE_LETTERS = frozenset({"c", "a", "v", "x", "z"})
#: Cocoa/Emacs text bindings that insert a newline, i.e. act like Return in a field.
_RETURN_EQUIVALENT_COMBOS = frozenset({"ctrl+m", "ctrl+j", "ctrl+o"})
#: App shortcuts that send (Mail: Send Message).
_SEND_COMBOS = frozenset({"cmd+shift+d"})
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
_WHY_CONTROL_TEXT = (
    "The text contains a Tab or another control character that can move it into a field "
    "nobody checked (such as a password field), so it is treated as a credential"
)
_WHY_UNKNOWN_DROP = (
    "Nothing identifiable is under the drop point (it may be the Trash), so it is treated "
    "as a delete"
)
_MAX_LABEL_IN_TEXT = 80
_MAX_COMMAND_IN_TEXT = 500
#: Typed or sent text shown on the card (R38); the full text is in ``full_what``.
_MAX_SENT_TEXT = 200

#: Unicode categories that are invisible or reorder text: control, format (bidi
#: overrides/isolates, zero-width), surrogate, private-use, unassigned, line/paragraph
#: separators. Always escaped on the card, removed before word matching.
_INVISIBLE_CATEGORIES = frozenset({"Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp"})
_NAMED_ESCAPES = {"\n": "\\n", "\r": "\\r", "\t": "\\t"}
#: Letters that render blank: Hangul fillers (U+115F, U+1160, U+3164, U+FFA0), the
#: braille blank (U+2800) and the combining grapheme joiner (U+034F).
_FILLERS = frozenset(chr(code) for code in (0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800, 0x034F))
_MARK_CATEGORIES = frozenset({"Mn", "Me"})
#: Typographic punctuation folded before matching: curly apostrophes, the ellipsis.
_PUNCTUATION = str.maketrans({0x2019: "'", 0x2018: "'", 0x2026: " "})
#: Cyrillic and Greek letters that look like Latin ones (word matching only).
_CONFUSABLES = str.maketrans(
    {
        # Cyrillic capitals: A B E K M H O P C T X Y I J S
        0x0410: "a", 0x0412: "b", 0x0415: "e", 0x041A: "k", 0x041C: "m", 0x041D: "h",
        0x041E: "o", 0x0420: "p", 0x0421: "c", 0x0422: "t", 0x0425: "x", 0x0423: "y",
        0x0406: "i", 0x0408: "j", 0x0405: "s",
        # Cyrillic small: a e o p c y x i j s d l q w h
        0x0430: "a", 0x0435: "e", 0x043E: "o", 0x0440: "p", 0x0441: "c", 0x0443: "y",
        0x0445: "x", 0x0456: "i", 0x0458: "j", 0x0455: "s", 0x0501: "d", 0x04CF: "l",
        0x051B: "q", 0x051D: "w", 0x04BB: "h",
        # Greek capitals: A B E Z H I K M N O P T Y X
        0x0391: "a", 0x0392: "b", 0x0395: "e", 0x0396: "z", 0x0397: "h", 0x0399: "i",
        0x039A: "k", 0x039C: "m", 0x039D: "n", 0x039F: "o", 0x03A1: "p", 0x03A4: "t",
        0x03A5: "y", 0x03A7: "x",
        # Greek small: o a v p i k u
        0x03BF: "o", 0x03B1: "a", 0x03BD: "v", 0x03C1: "p", 0x03B9: "i", 0x03BA: "k",
        0x03C5: "u",
        # Latin small capitals: a b c d e f g h i j k l m n o p q r s t u v w y z
        0x1D00: "a", 0x0299: "b", 0x1D04: "c", 0x1D05: "d", 0x1D07: "e", 0xA730: "f",
        0x0262: "g", 0x029C: "h", 0x026A: "i", 0x1D0A: "j", 0x1D0B: "k", 0x029F: "l",
        0x1D0D: "m", 0x0274: "n", 0x1D0F: "o", 0x1D18: "p", 0xA7AF: "q", 0x0280: "r",
        0xA731: "s", 0x1D1B: "t", 0x1D1C: "u", 0x1D20: "v", 0x1D21: "w", 0x028F: "y",
        0x1D22: "z",
    }
)
#: Word boundaries hidden in identifiers: camelCase / HTMLButton, snake_case, kebab-case.
_CAMEL_BOUNDARY = re.compile(
    r"(?<=[a-z])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])|(?<=[0-9])(?=[A-Z][a-z])"
)
_IDENTIFIER_SEPARATORS = str.maketrans({"_": " ", "-": " "})


def _norm(text: str) -> str:
    """The SPLIT skeleton: used for target keys, exact name checks and "is it labelled".

    Word rules never search this alone; they search ``_match`` (both forms, R51).

    Compatibility-decomposed (NFKD: full-width and circled letters become plain ones),
    combining marks, invisible characters and blank fillers removed, Cyrillic/Greek
    look-alikes and small capitals folded to Latin, recomposed (NFKC), identifiers split
    (``DeleteAll``, ``delete_all``, ``delete-all`` all read "delete all"), case-folded,
    with straight apostrophes and single spaces. A label with a combining accent, a
    zero-width space, a Hangul filler or a Cyrillic "e" inside "delete" still reads
    "delete".
    """
    return _skeleton(text, split=True)


def _skeleton(text: str, *, split: bool) -> str:
    text = unicodedata.normalize("NFKD", text.translate(_PUNCTUATION))
    kept: list[str] = []
    for ch in text:
        if ch.isspace():
            kept.append(" ")
        elif ch in _FILLERS:
            continue
        elif unicodedata.category(ch) in _INVISIBLE_CATEGORIES | _MARK_CATEGORIES:
            continue
        else:
            kept.append(ch)
    text = unicodedata.normalize("NFKC", "".join(kept).translate(_CONFUSABLES))
    if split:
        text = _CAMEL_BOUNDARY.sub(" ", text).translate(_IDENTIFIER_SEPARATORS)
    return " ".join(text.lower().split())


#: Between the two forms in ``_match``: no word pattern can span it (``\s?`` is one char).
_FORM_SEPARATOR = "\n\n\n"


def _match(text: str) -> str:
    """What every word and pattern rule searches (R51): the SPLIT form ("DeleteAll" reads
    "delete all") and the JOINED form ("DeLete" reads "delete", which splitting would turn
    into "de lete"), so a match in either form counts. The joined form comes last, so an
    end-anchored rule (the executable extension) still sees the end of the label."""
    split, joined = _skeleton(text, split=True), _skeleton(text, split=False)
    return split if split == joined else f"{split}{_FORM_SEPARATOR}{joined}"


_BACKSLASH = chr(0x5C)


def _escape_char(ch: str) -> str:
    if ch == _BACKSLASH:
        return _BACKSLASH * 2  # R30: so literal "\\n" text can't pass for an escape
    if ch in _NAMED_ESCAPES:
        return _NAMED_ESCAPES[ch]
    category = unicodedata.category(ch)
    if (
        category in _INVISIBLE_CATEGORIES
        or ch in _FILLERS
        or (category == "Zs" and ch != " ")
    ):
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


def _word_categories(label: str, *, submit: bool) -> set[GuardCategory]:
    """The word rules on a normalised label; submit words only count when ``submit``."""
    found: set[GuardCategory] = set()
    if _PURCHASE_WORDS.search(label):
        found.add(GuardCategory.PURCHASE)
    if _DELETE_WORDS.search(label):
        found.add(GuardCategory.DELETE)
    if _DISCARD_WORDS.search(label):
        found.add(GuardCategory.DISCARD_UNSAVED)
    if _PERMISSION_WORDS.search(label) and not _REFUSE_PERMISSION_WORDS.search(label):
        found.add(GuardCategory.PERMISSION)
    if submit and _SUBMIT_WORDS.search(label) and not _DISCARD_WORDS.search(label):
        found.add(GuardCategory.SEND_SUBMIT)
    return found


def _is_control(ch: str) -> bool:
    """A control or line/paragraph-separator character (tab, escape, NEL, U+2028, ...)."""
    return unicodedata.category(ch) in ("Cc", "Zl", "Zp")


def _has_control(text: str) -> bool:
    """Any control or line/paragraph-separator character (a terminal may run on it)."""
    return any(_is_control(ch) for ch in text)


def _without_trailing_newline(text: str) -> str:
    """``text`` minus ONE trailing ``\\r\\n``, ``\\n`` or ``\\r`` (a single final Return)."""
    for ending in ("\r\n", "\n", "\r"):
        if text.endswith(ending):
            return text[: -len(ending)]
    return text


# --- the guard ------------------------------------------------------------------------


class Guard:
    """Classifies actions and remembers the owner's guard decisions for one session."""

    def __init__(self) -> None:
        self._denied: set[str] = set()
        self._task_allowed: set[str] = set()

    def check(self, action: PlannedAction, state: ScreenState) -> GuardVerdict | None:
        """The verdict for ``action`` on ``state``, or ``None`` if it needs no OK.

        ``state`` must be the SAME ScreenState the action was validated against: element
        ids are only meaningful within one perceive (for Task 5: never re-perceive
        between ``validate_action`` and ``check``).
        """
        return _Classifier(action, state).verdict()

    def record(self, verdict: GuardVerdict, decision: Decision) -> None:
        """Remember the owner's decision for this target.

        A denial (or timeout) is final for the session: it withdraws any task allowance,
        and a later ``"task"`` for the same target raises ``ValueError`` (the session
        never re-asks a denied target, I7). Also raises ``ValueError`` for an unknown
        decision, or for ``"task"`` when the verdict does not permit "Allow for this task".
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
            if key in self._denied:
                raise ValueError("this target was denied; it stays denied for the session")
            self._task_allowed.add(key)

    def new_task(self) -> None:
        """Start a new task: "Allow for this task" allowances end, denials stay (R29)."""
        self._task_allowed.clear()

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


def _without_www(host: str) -> str:
    return host[len("www.") :] if host.startswith("www.") else host


def _is_selection(el: Element) -> bool:
    return el.role in _SELECTION_ROLES or el.subrole in _SELECTION_SUBROLES


def _is_dialog(el: Element) -> bool:
    return el.role in _DIALOG_ROLES or el.subrole in _DIALOG_SUBROLES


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
        self.drop_known = self._drop_target_known()
        self.drop_outside_window = self._drop_outside_front_window()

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

    def _drop_target_known(self) -> bool:
        """Whether the drop lands on a specific element (not nothing, not a container)."""
        dest = self.destination
        if dest is None or dest.role in _DROP_CONTAINER_ROLES:
            return False
        source = self.target
        if source is not None:
            source_area = source.frame[2] * source.frame[3]
            dest_area = dest.frame[2] * dest.frame[3]
            if source_area > 0 and dest_area > _MAX_DROP_AREA_RATIO * source_area:
                return False
        return True

    def _front_window(self) -> Element | None:
        windows = [el for el in self.state.elements if el.role == "AXWindow"]
        focused = [el for el in windows if el.focused]
        candidates = focused or windows
        return candidates[0] if candidates else None

    def _drop_outside_front_window(self) -> bool:
        """Whether the drop point lies outside the front window (Dock, Trash, desktop)."""
        if self.action.name != "drag":
            return False
        window = self._front_window()
        if window is None:
            return False
        if self.to_point is not None:
            x, y = self.to_point
        elif self.destination is not None:
            fx, fy, fw, fh = self.destination.frame
            x, y = fx + fw / 2, fy + fh / 2
        else:
            return False
        return not _contains(window.frame, x, y)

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
        target_key, named = self._target_key(category)
        return GuardVerdict(
            category=category,
            what=self._what(category),
            why=self._why(category),
            target_key=target_key,
            # I5: "Allow for this task" only for a target identified by name.
            allow_for_task_permitted=GuardVerdict.permits_task(category) and named,
            frame=self._frame(category),
            full_what=self._what(category, full=True),
        )

    def _in_settings(self) -> bool:
        return self.bundle in _SETTINGS_BUNDLES

    def _in_credential_app(self) -> bool:
        return self.bundle in _CREDENTIAL_BUNDLES

    def _in_terminal(self, el: Element | None) -> bool:
        """A terminal app, or a code editor whose integrated terminal is ``el``."""
        if self.bundle in _TERMINAL_BUNDLES:
            return True
        if self.bundle not in _EDITOR_BUNDLES and not self.bundle.startswith(
            _EDITOR_BUNDLE_PREFIXES
        ):
            return False
        # Fail closed: with the receiver unknown it may be the integrated terminal.
        return el is None or "terminal" in _match(el.label)

    def _sends_on_return(self, el: Element) -> bool:
        """Whether Return in ``el`` submits: single-line fields, any web field, chat apps."""
        return _is_single_line(el) or bool(self.host) or self.bundle in _CHAT_BUNDLES

    def _label_categories(self, el: Element) -> set[GuardCategory]:
        """Categories implied by activating ``el`` (a click, or Space/Return on it).

        Only focusing a text field is exempt (fail closed: menu-bar items and containers
        are classified by their own label too). A target that is not itself actionable
        (static text or an image inside a button, a generic group) is also classified by
        each enclosing non-container element (by frame containment, smallest first) up
        to the first actionable one; page and window titles are not part of that walk.
        """
        if _is_text_entry(el):
            return set()
        found = self._own_label_categories(el)
        if el.role in _ACTIONABLE_ROLES and not _is_selection(el):
            if not _norm(el.label) and (el.role in _COMMAND_ROLES or el.role == "AXLink"):
                # An unlabelled icon button: the text/images inside it say what it does.
                for inner in self.state.elements:
                    if inner.id != el.id and _inside(inner.frame, el.frame):
                        short = len(_norm(inner.label).split()) <= _MAX_GENERIC_SUBMIT_WORDS
                        found |= _word_categories(_match(inner.label), submit=short)
            return found
        enclosing = sorted(
            (
                other
                for other in self.state.elements
                if other.id != el.id
                and other.role not in _CONTAINER_ROLES
                and not _is_text_entry(other)
                and _inside(el.frame, other.frame)
            ),
            key=lambda other: other.frame[2] * other.frame[3],
        )
        for other in enclosing:
            found |= self._own_label_categories(other)
            if other.role in _ACTIONABLE_ROLES and not _is_selection(other):
                break  # R26': the walk continues past rows and cells
        return found

    def _own_label_categories(self, el: Element) -> set[GuardCategory]:
        """The word rules applied to ``el``'s own label.

        R26': selected content (rows, cells, list items) and static text inside a table,
        outline or list never counts by its own label. Elsewhere it keeps the delete,
        purchase, discard and permission words, but not the submit words.
        """
        label = _match(el.label)
        if _is_selection(el) or el.role in _STATIC_ROLES:
            if self._in_list_container(el):
                return set()
            return _word_categories(label, submit=False)
        words = len(_norm(el.label).split())
        short = words <= _MAX_GENERIC_SUBMIT_WORDS
        found = _word_categories(label, submit=el.role in _COMMAND_ROLES or short)
        if self._is_price(el, label, words):
            found.add(GuardCategory.PURCHASE)
        store_words = _STORE_PURCHASE_WORDS.get(self.bundle)
        if store_words is not None and el.role == "AXButton" and store_words.search(label):
            found.add(GuardCategory.PURCHASE)
        if el.role == "AXButton" and not _BACK_OUT_WORDS.search(label):
            if self._in_destructive_dialog(el):
                found.add(GuardCategory.DELETE)  # unknown dialog button: err toward guarding
            elif _DIALOG_DELETE_WORDS.search(label) and self._dialogs_containing(el):
                found.add(GuardCategory.DELETE)  # Clear / Reset / Replace in a dialog
        return found

    @staticmethod
    def _is_price(el: Element, label: str, words: int) -> bool:
        """A price on a command button (or a short link): "$4.99", "AED 120", "9.99"."""
        if el.role not in _COMMAND_ROLES and not (
            el.role == "AXLink" and words <= _MAX_GENERIC_SUBMIT_WORDS
        ):
            return False
        if _PRICE.search(label):
            return True
        return bool(_BARE_AMOUNT.search(label)) and words <= _MAX_PRICE_LABEL_WORDS

    def _in_list_container(self, el: Element) -> bool:
        return any(
            other.role in _LIST_CONTAINER_ROLES
            and other.id != el.id
            and _inside(el.frame, other.frame)
            for other in self.state.elements
        )

    def _dialogs_containing(self, el: Element) -> list[Element]:
        return [
            other
            for other in self.state.elements
            if _is_dialog(other) and other.id != el.id and _inside(el.frame, other.frame)
        ]

    def _dialogs(self) -> list[Element]:
        return [el for el in self.state.elements if _is_dialog(el)]

    def _dialog_buttons(self) -> list[Element]:
        dialogs = self._dialogs()
        return [
            el
            for el in self.state.elements
            if el.role == "AXButton" and any(_inside(el.frame, d.frame) for d in dialogs)
        ]

    def _in_destructive_dialog(self, button: Element) -> bool:
        for dialog in self._dialogs_containing(button):
            texts = [
                _match(f"{el.label} {el.value}")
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

    def _intent_categories(self) -> set[GuardCategory]:
        """R27: with no element to classify, the model's own ``intent`` is the evidence."""
        return _word_categories(_match(self.action.intent), submit=True)

    def _says_nothing(self, el: Element) -> bool:
        """I4: a target whose own labels can't tell what a click does.

        A window, web area or scroll area; a group with no labelled element inside; an
        unlabelled actionable element with no labelled element inside.
        """
        if el.role in _OPAQUE_ROLES:
            return True
        if el.role == "AXGroup" or (el.role in _ACTIONABLE_ROLES and not _norm(el.label)):
            return not any(
                other.id != el.id and _norm(other.label) and _inside(other.frame, el.frame)
                for other in self.state.elements
            )
        return False

    def _classify_click(self) -> set[GuardCategory]:
        found = self._environment()
        target = self.target
        if target is not None:
            found |= self._label_categories(target)
            if self.bundle in _SCRIPT_BUNDLES and _RUN_WORDS.search(_match(target.label)):
                found.add(GuardCategory.SHELL)  # I2: Run in Script Editor / Automator
        if target is None or self._says_nothing(target) or self.state.truncated:
            found |= self._intent_categories()  # R27 / I4
        return found

    def _opens_executable(self, elements: Iterable[Element]) -> bool:
        return any(_EXECUTABLE_NAME.search(_match(el.label)) for el in elements)

    def _with_enclosing(self, el: Element) -> list[Element]:
        """``el`` and every element whose frame contains it (smallest first)."""
        enclosing = sorted(
            (o for o in self.state.elements if o.id != el.id and _inside(el.frame, o.frame)),
            key=lambda o: o.frame[2] * o.frame[3],
        )
        return [el, *enclosing]

    def _classify_double_click(self) -> set[GuardCategory]:
        found = self._classify_click()
        if self.target is not None and self._opens_executable(self._with_enclosing(self.target)):
            found.add(GuardCategory.SHELL)  # I3: opening a script, app or installer runs it
        return found

    def _typing_receiver_known(self) -> bool:
        """Whether the element that will receive typed text is known (R25').

        A text-entry element is known. Anything else is known ONLY when no secure
        element is on screen and either
        * it is the FOCUSED element, reached without an element id or point, and it is a
          document surface: an AXWebArea, or (canvas tier) an AXGroup / AXScrollArea; or
        * it is a canvas-tier point that lands on an element other than a window.
        Never a window, never a non-field element id chosen by the model.
        """
        target = self.target
        if target is None:
            return False
        if _is_text_entry(target):
            return True
        if "element_id" in self.args or target.role == "AXWindow":
            return False
        if any(_is_secure(el) for el in self.state.elements):
            return False
        canvas = self.state.tier == "canvas"
        if self.point is not None:
            return canvas
        # No id and no point: the target is the focused element (Ruling 12).
        return target.role == "AXWebArea" or (
            canvas and target.role in ("AXGroup", "AXScrollArea")
        )

    def _classify_type_text(self) -> set[GuardCategory]:
        found = self._environment()
        target = self.target
        if target is None or not self._typing_receiver_known():
            found.add(GuardCategory.CREDENTIAL)
            return found
        if self._holds_credential(target):
            found.add(GuardCategory.CREDENTIAL)
        text = str(self.args.get("text", ""))
        if self._in_terminal(target):
            if _has_control(text):
                found.add(GuardCategory.SHELL)  # any control character may run the command
            return found
        body = _without_trailing_newline(text)
        if any(_is_control(ch) and ch not in "\n\r" for ch in body):
            # C1: Tab (or any other control character) moves focus or acts as a key, so
            # the rest of the text lands in a field nobody checked (e.g. the password).
            found.add(GuardCategory.CREDENTIAL)
        elif ("\n" in body or "\r" in body) and self._has_secure_element():
            # C1: a Return mid-text submits or moves on in a form that holds a secret field.
            found.add(GuardCategory.CREDENTIAL)
        if ("\n" in text or "\r" in text) and self._sends_on_return(target):
            found.add(GuardCategory.SEND_SUBMIT)
        return found

    def _has_secure_element(self) -> bool:
        return any(_is_secure(el) for el in self.state.elements)

    @staticmethod
    def _holds_credential(el: Element | None) -> bool:
        """A secure field, or one whose label names a password, card number, code, ..."""
        return el is not None and (_is_secure(el) or bool(_CREDENTIAL_WORDS.search(_match(el.label))))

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
        navigation = self._terminal_navigation(key, modifiers)
        if self._in_terminal(focused) and not navigation:
            found.add(GuardCategory.SHELL)  # fail closed: ctrl+m, ctrl+j, paste, ... can run
        if self._holds_credential(focused) and not navigation:
            # C2: typing a secret key by key (or pasting it) is still entering a credential.
            found.add(GuardCategory.CREDENTIAL)
        combo = "+".join([*sorted(modifiers), key])
        text_focus = focused is not None and _is_text_entry(focused)
        if key in _RETURN_KEYS or combo in _RETURN_EQUIVALENT_COMBOS:
            if (
                focused is None
                or (modifiers & _SUBMIT_MODIFIERS and key in _RETURN_KEYS)
                or self._sends_on_return(focused)
            ):
                found.add(GuardCategory.SEND_SUBMIT)
            if focused is not None:
                found |= self._label_categories(focused)
            found |= self._dialog_default_categories()  # I1: Return presses the default
        elif key in _ACTIVATE_KEYS and focused is not None:
            found |= self._label_categories(focused)
        elif key in _DELETE_KEYS and ("cmd" in modifiers or not text_focus):
            # cmd+delete moves the selection to the Trash; a plain Delete with a row,
            # cell, image, list or page focused deletes the selected item (I1).
            found.add(GuardCategory.DELETE)
        if (
            modifiers == {"cmd"}
            and len(key) == 1
            and key.isalpha()
            and key not in _DIALOG_SAFE_LETTERS
        ):
            found |= self._dialog_letter_categories(key)  # I1: cmd+d = Don't Save, ...
        if combo in _SEND_COMBOS:
            found.add(GuardCategory.SEND_SUBMIT)  # I1: Mail's Send Message
        if (key == "#" or (key == "3" and modifiers == {"shift"})) and self.host and not (
            text_focus
        ):
            found.add(GuardCategory.DELETE)  # I1: "#" deletes the selection in web mail
        if combo in _OPEN_KEYS and self._opens_executable(self._selection_targets(focused)):
            found.add(GuardCategory.SHELL)  # I3: open the selected script / installer
        if focused is None:
            found |= self._intent_categories()
        return found

    def _selection_targets(self, focused: Element | None) -> list[Element]:
        """What a keyboard "open" acts on: the focused element and selected elements."""
        selected = [el for el in self.state.elements if el.selected]
        return ([focused] if focused is not None else []) + selected

    def _dialog_default_categories(self) -> set[GuardCategory]:
        """Return in a dialog presses its default button, which the map doesn't mark:
        take every button that does not back out (fail closed)."""
        found: set[GuardCategory] = set()
        for button in self._dialog_buttons():
            if not _BACK_OUT_WORDS.search(_match(button.label)):
                found |= self._own_label_categories(button)
        return found

    def _dialog_letter_categories(self, letter: str) -> set[GuardCategory]:
        """cmd+<letter> in a dialog: the buttons it may press (e.g. cmd+d = Don't Save)."""
        if not self._dialogs():
            return set()
        found = self._dialog_default_categories()
        for button in self._dialog_buttons():
            label = _match(button.label)
            if label.startswith(letter) or any(w.startswith(letter) for w in label.split()):
                found |= self._own_label_categories(button)
        return found

    def _classify_drag(self) -> set[GuardCategory]:
        found = self._environment()
        destination = self.destination
        if not self.drop_known:
            # Nothing specific under the drop point (nothing at all, a container, or an
            # area far larger than the item): it may be the Trash, which is not part of
            # the front app's element map. Fail closed.
            found.add(GuardCategory.DELETE)
        elif destination is not None and _DROP_DELETE_WORDS.search(_match(destination.label)):
            found.add(GuardCategory.DELETE)
        if self.drop_outside_window:
            found.add(GuardCategory.DELETE)  # R28: Dock / Trash / desktop, fail closed
        if self.target is None or destination is None:
            found |= self._intent_categories()
        return found

    def _classify_run_shell(self) -> set[GuardCategory]:
        return {GuardCategory.SHELL}

    def _classify_open_app(self) -> set[GuardCategory]:
        raw = str(self.args.get("name", "")).strip().rsplit("/", 1)[-1]
        if raw.lower().endswith(".app"):
            raw = raw[: -len(".app")]
        if _norm(raw) in _SETTINGS_APP_NAMES or raw.lower() in _SETTINGS_BUNDLES:
            return {GuardCategory.SETTINGS}
        return set()

    def _navigate_url(self) -> str:
        return str(self.args.get("url", ""))

    def _navigate_host(self) -> str:
        return self._host(self._navigate_url())

    def _classify_navigate(self) -> set[GuardCategory]:
        """R37 + R52: opening a URL can carry data out (in the host, path or query).

        SEND_SUBMIT unless it stays on the browser's current host (case-insensitive, one
        leading ``www.`` ignored) with no query and no userinfo. No current host, or an
        app that is not a known browser, counts as a different host. Same-host paths
        stay unguarded: the page itself could already send data to its own host.
        """
        try:
            parts = urlsplit(self._navigate_url())
            target_host = (parts.hostname or "").lower()
        except ValueError:  # pragma: no cover - validate_action only passes parseable URLs
            return {GuardCategory.SEND_SUBMIT}  # fail closed
        current = self.host if self.bundle in _BROWSER_BUNDLES else ""
        if not current or _without_www(target_host) != _without_www(current):
            return {GuardCategory.SEND_SUBMIT}
        if parts.query or "@" in parts.netloc:
            return {GuardCategory.SEND_SUBMIT}
        return set()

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

    def _what(self, category: GuardCategory, *, full: bool = False) -> str:
        """Card text; ``full`` disables shortening (never the escaping).

        R38: a non-credential ``type_text`` shows the text being typed, and a Return that
        submits a field shows the field's value. A credential card never shows either.
        """
        text = self._what_base(full=full)
        if category is GuardCategory.CREDENTIAL:
            return text
        sent = self._sent_text()
        if sent:
            text += f" -- sending: {_visible(sent, None if full else _MAX_SENT_TEXT)}"
        return text

    def _sent_text(self) -> str:
        name = self.action.name
        if name == "type_text":
            return str(self.args.get("text", ""))
        if name == "key" and self.target is not None and not _is_secure(self.target):
            key = str(self.args.get("combo", "")).split("+")[-1]
            if key in _RETURN_KEYS and _is_text_entry(self.target):
                return self.target.value
        return ""

    def _what_base(self, *, full: bool) -> str:
        name, args, target = self.action.name, self.args, self.target
        label_limit = None if full else _MAX_LABEL_IN_TEXT
        where = self._where(label_limit)
        if name == "navigate":
            # R52: always the whole URL, escaped (the secret may sit at its end).
            return f"Open web address {_visible(self._navigate_url())}"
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
        if category is GuardCategory.CREDENTIAL and self.action.name == "type_text":
            if not self._typing_receiver_known():
                return _WHY_UNKNOWN_FIELD
            target = self.target
            if not self._holds_credential(target) and not self._in_credential_app():
                return _WHY_CONTROL_TEXT
        if category is GuardCategory.DELETE and self.action.name == "drag" and (
            not self.drop_known
        ):
            return _WHY_UNKNOWN_DROP
        return _WHY[category]

    def _target_key(self, category: GuardCategory) -> tuple[str, bool]:
        """``(target_key, named)``: ``named`` is False when nothing names the target
        (an unlabelled element, a bare point, a key with nothing focused); then "Allow for
        this task" is not offered (I5)."""
        name, args = self.action.name, self.args
        if name == "run_shell":
            return f"{category.value}||run_shell|{args['command']}", True
        if name == "navigate":
            return f"{category.value}|{self._navigate_host()}|navigate|", True  # R37
        scope = self.host or self.state.bundle_id
        if name == "open_app":
            return f"{category.value}|{scope}|open_app|{_norm(str(args['name']))}", True
        combo = f"|{_norm(str(args['combo']))}" if name == "key" else ""
        target = self.target
        if name == "drag" and category is GuardCategory.DELETE:
            # Dropping onto the Trash: the drop target is what is being guarded.
            if self.destination is not None:
                target = self.destination
            elif self.to_point is not None:
                x, y = self.to_point
                return f"{category.value}|{scope}|point|{round(x)},{round(y)}", False
        if target is not None:
            label = _norm(target.label)
            key = f"{category.value}|{scope}|{target.role}|{label}{combo}"
            if label:
                return key, True
            x, y = target.frame[0], target.frame[1]
            return f"{key}|@{round(x)},{round(y)}", False
        if name == "key":
            return f"{category.value}|{scope}|key{combo}", False
        if self.point is not None:
            x, y = self.point
            return f"{category.value}|{scope}|point|{round(x)},{round(y)}", False
        return f"{category.value}|{scope}|{name}|", False

    def _frame(self, category: GuardCategory) -> tuple[float, float, float, float] | None:
        if self.action.name == "drag" and category is GuardCategory.DELETE:
            # Outline where the item would be dropped (the Trash, a "Deleted" folder).
            if self.destination is not None:
                return self.destination.frame
            if self.to_point is not None:
                return (self.to_point[0], self.to_point[1], 0.0, 0.0)
        if self.target is not None:
            return self.target.frame
        if self.point is not None:
            return (self.point[0], self.point[1], 0.0, 0.0)
        return None
