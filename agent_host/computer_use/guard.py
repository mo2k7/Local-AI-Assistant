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

import hashlib
import json
import re
import unicodedata
from collections.abc import Iterable
from dataclasses import dataclass, replace
from enum import StrEnum
from typing import Any, Literal
from urllib.parse import unquote, urlsplit, urlunsplit

from agent_host.computer_use.actions import PlannedAction, canonical_combo
from agent_host.computer_use.screen_state import (
    CONTAINER_ROLES,
    Element,
    ScreenState,
    is_container,
)


_Frame = tuple[float, float, float, float]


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
    UNKNOWN = "unknown"


#: Categories for which "Allow for this task" is never offered (spec §8a).
NO_TASK_SCOPE = frozenset(
    {GuardCategory.SHELL, GuardCategory.PURCHASE, GuardCategory.CREDENTIAL, GuardCategory.DELETE, GuardCategory.UNKNOWN}
)

#: Ruling 104: actions that land at a physical point (an element id is its frame centre).
_POINTED_ACTIONS = frozenset({"click", "double_click", "right_click", "scroll", "drag"})

#: Ruling 100: cards the owner must confirm with Touch ID / the login password. The ONE
#: list on the Python side (sent as ``owner_auth`` on ``ui.guard``); the app enforces it
#: and treats the union of this flag and its own list as authoritative (fail closed).
OWNER_AUTH_CATEGORIES = frozenset(
    {
        GuardCategory.SHELL, GuardCategory.CREDENTIAL, GuardCategory.PURCHASE,
        GuardCategory.DELETE, GuardCategory.PERMISSION, GuardCategory.SETTINGS,
        GuardCategory.UNKNOWN,
    }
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
    GuardCategory.UNKNOWN,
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
    #: H4: the key denials are also matched on (defaults to ``target_key``). A bare
    #: Space / Return on a button shares its click's ``deny_key``, so a denied button stays
    #: denied when re-proposed by keyboard; task allowances only ever use ``target_key``.
    deny_key: str = ""
    #: Ruling 105b: the keys of the elements the click may land on (under its physical
    #: point) that are not the named one and not containers; a denial covers them too.
    landing_keys: tuple[str, ...] = ()
    #: Ruling 107: the identity (not category) key of the element a pointed action is
    #: keyed on; a denial records it so the element is refused when it is a landing later.
    element_key: str = ""

    def __post_init__(self) -> None:
        if not self.full_what:
            object.__setattr__(self, "full_what", self.what)
        if not self.deny_key:
            object.__setattr__(self, "deny_key", self.target_key)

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
#: Currency symbols: $ EUR GBP JPY/CNY-yen, INR, THB, KRW, TRY, RUB, NGN, PHP, VND, ILS,
#: the CJK yuan/yen ideographs and the rial sign. Labels are matched after NFKC, which
#: turns some symbols into letters (the rial sign becomes four Arabic letters), so both
#: forms count.
_CURRENCY_CODEPOINTS = (
    0x24, 0x20AC, 0x00A3, 0x00A5, 0x20B9, 0x0E3F, 0x20A9, 0x20BA, 0x20BD, 0x20A6, 0x20B1,
    0x20AB, 0x20AA, 0x5143, 0x5186, 0xFDFC,
)
_CURRENCY_FORMS = sorted(
    {form for c in _CURRENCY_CODEPOINTS for form in (chr(c), unicodedata.normalize("NFKC", chr(c)))},
    key=len,
    reverse=True,
)
_CURRENCY_SYMBOLS = "(?:" + "|".join(re.escape(form) for form in _CURRENCY_FORMS) + ")"
_CURRENCY_CODES = (
    r"(?:aed|usd|eur|gbp|sar|inr|thb|krw|jpy|cny|rub|try|qar|kwd|bhd|omr|pkr)"
)
#: A price: a currency symbol or code next to digits ("$4.99", "4,99 EUR", "AED 120",
#: "Rs. 499").
_PRICE = re.compile(
    rf"{_CURRENCY_SYMBOLS}\s?\d|\d\s?{_CURRENCY_SYMBOLS}"
    rf"|\b{_CURRENCY_CODES}\s?\d|\d\s?{_CURRENCY_CODES}\b"
    r"|\brs\.?\s?\d"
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
#: G1: a button backs out of a dialog ONLY when its whole label is one of these (and it
#: matches no other rule): "Close Account" or "Cancel Subscription" are not back-outs.
_BACK_OUT_PHRASES = frozenset(
    {
        "cancel", "close", "no", "not now", "later", "back", "go back", "keep",
        "keep editing", "stay", "dismiss", "never mind", "done reading",
    }
)
#: G8: the Gatekeeper prompt ("... downloaded from the Internet. Are you sure ...").
_GATEKEEPER_BUNDLES = frozenset({"com.apple.coreservicesuiagent"})
_GATEKEEPER_TEXT = re.compile(r"downloaded from the internet|are you sure you want to open")
_OPEN_WORDS = _words("open")
_OPEN_MENU_ITEM = re.compile(r"^open\b")
_OPEN_WITH_ITEM = re.compile(r"^open with\b")
#: G5: how deep below an unlabelled element its text is read; G8: below a row.
_DESCENDANT_DEPTH = 3
_ROW_NAME_DEPTH = 2
_NAME_ROLES = frozenset({"AXTextField", "AXStaticText"})
#: H3: unlabelled controls read EVERYTHING inside them (no depth limit).
_SCAN_ALL_ROLES = frozenset(
    {"AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXCell",
     "AXPopUpButton"}
)
#: H4: roles whose bare Space / Return is the same as a click, for denials only.
_COLLAPSE_ROLES = frozenset(
    {"AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXPopUpButton"}
)
_BARE_ACTIVATION_COMBOS = frozenset({"space", "return", "enter", "keypad_enter"})
#: H2: Open With one of these runs the file, whatever its name.
_RUNNER_APP_NAMES = frozenset(
    {
        "terminal", "iterm", "iterm2", "warp", "kitty", "alacritty", "wezterm", "ghostty",
        "hyper", "tabby", "rio", "wave", "zed", "script editor", "automator",
        "python launcher", "iterm 2",
    }
)
#: R1: Finder decorates Open With entries: "Terminal (default)", "iTerm 2",
#: "Terminal (2.14)", "Terminal.app (default)", "Terminal - default".
_RUNNER_DECORATIONS = (
    re.compile(r"\s*\([^()]*\)\s*$"),  # a trailing parenthesised suffix
    re.compile(r"\s+[-" + chr(0x2013) + chr(0x2014) + r"]\s+.*$"),  # " - default"
    re.compile(r"\.app$"),
)
#: A version / number token ("2", "2.14", "v3.5.2"), stripped from the end one at a time.
_VERSION_TOKEN = re.compile(r"v?\d[\w.]*")
#: H5 (Ruling 69): Return in a launcher can open or run any result.
_LAUNCHER_BUNDLES = frozenset(
    {
        "com.apple.spotlight", "com.runningwithcrayons.alfred",
        "com.runningwithcrayons.alfred-preferences", "com.raycast.macos",
        "at.obdev.launchbar",
    }
)
_SYSTEM_UI_SERVER = "com.apple.systemuiserver"
#: IDNA 2003 and 2008 map these differently, so a punycode form would mislead.
_IDNA_DEVIATIONS = frozenset(chr(c) for c in (0x00DF, 0x03C2, 0x200D, 0x200C))
#: G3/G4: surfaces a printable key types into when no field has focus.
_DOCUMENT_SURFACES = frozenset({"AXWebArea", "AXGroup", "AXScrollArea", "AXWindow"})
#: R52 minor: default ports, so "https://x:443" is the same origin as "https://x".
_DEFAULT_PORTS = {"https": 443, "http": 80}
_WHY_LOOKALIKE_HOST = (
    "This web address uses lookalike characters: letters from other alphabets in the "
    "host name can imitate a familiar site"
)

_TEXT_ENTRY_ROLES = frozenset(
    {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"}
)
_MULTILINE_ROLES = frozenset({"AXTextArea"})
#: Containers (screen_state.CONTAINER_ROLES, the one list): their label is a title
#: (window, page, list). The walk up enclosing elements skips them but still reads groups
#: and layout areas (R26'), and a drop onto any of them is not a specific drop target.
_WALK_SKIPPED_ROLES = CONTAINER_ROLES - {"AXGroup", "AXLayoutArea"}
#: A drop onto one of these is not a specific drop target (fail closed).
_DROP_CONTAINER_ROLES = CONTAINER_ROLES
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
_OPEN_KEYS = frozenset({"o", "down"})  # with cmd (and any other modifiers)
_DIALOG_SUBROLES = frozenset(
    {"AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"}
)

_SETTINGS_BUNDLES = frozenset({"com.apple.systempreferences", "com.apple.settings"})
_SETTINGS_APP_NAMES = frozenset({"system settings", "system preferences", "settings"})
_CREDENTIAL_BUNDLES = frozenset(
    {
        "com.apple.securityagent", "com.apple.keychainaccess", "com.apple.passwords",
        # G6: password managers, treated exactly like Passwords.app.
        "com.1password.1password", "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx", "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal", "com.keepersecurity.passwordmanager",
        "com.lastpass.lastpass", "org.keepassxc.keepassxc", "in.sinew.enpass-desktop",
        "com.markmcguill.strongbox.mac", "me.proton.pass.electron",
    }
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
    GuardCategory.UNKNOWN: "The effect cannot be determined from a trustworthy control; inspect the target before allowing it",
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


SHELL_WRITES_HEADING = "Writes outside allowed folders (one path per line):"
SHELL_RIGHTS_HEADING = "Rights for this run:"
SHELL_GIT_ARGV_HEADING = "Creates a repository, running git without a shell (one argument per line):"


def shell_rights_lines(rights: Any) -> list[str]:
    """Ruling 75: what a run_shell needs beyond the default sandbox, one card line each
    (the app shows the same lines from the card's ``shell_rights``)."""
    if not isinstance(rights, dict):
        return []
    lines = []
    if rights.get("network") is True:
        lines.append("Needs: network access")
    paths = [str(p) for p in rights.get("extra_write_paths") or []]
    if paths:
        # Ruling 75b: one path per line, never joined (the app shows the same lines).
        lines.append(SHELL_WRITES_HEADING)
        lines.extend(_visible(p) for p in paths)
    if rights.get("allow_open") is True:
        lines.append("Opens apps or files (open)")
    argv = [str(a) for a in rights.get("git_argv") or []]
    if argv:
        # Ruling 77f: run as these arguments, no shell; one per line like the app shows.
        lines.append(SHELL_GIT_ARGV_HEADING)
        lines.extend(_visible(a) for a in argv)
    # M4: their own section, after the command.
    return [SHELL_RIGHTS_HEADING, *lines] if lines else []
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
_REMOVED_CATEGORIES = _INVISIBLE_CATEGORIES | _MARK_CATEGORIES
# ASCII has no compatibility, confusable, filler or combining-mark transforms.
# Whitespace must become a boundary before the other control characters disappear.
_ASCII_SKELETON = {
    code: " " if chr(code).isspace() else None
    for code in range(128)
    if chr(code).isspace() or unicodedata.category(chr(code)) in _REMOVED_CATEGORIES
}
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


#: Ruling 82: the rules match the FULL text (they are linear-time), but no single label,
#: value or argument longer than this is examined at all: the action fails closed with an
#: allow-once SEND_SUBMIT verdict instead (see ``_Classifier._oversize_verdict``).
_MAX_EXAMINED_CHARS = 20_000
_WHY_TOO_LONG = "Content too long to check " + chr(0x2014) + " review it yourself"


def _skeleton(text: str, *, split: bool) -> str:
    """The one choke point: every word / pattern rule input passes through here."""
    if text.isascii():
        text = text.translate(_ASCII_SKELETON)
    else:
        text = unicodedata.normalize("NFKD", text.translate(_PUNCTUATION))
        kept: list[str] = []
        for ch in text:
            if ch.isspace():
                kept.append(" ")
            elif ch in _FILLERS:
                continue
            elif unicodedata.category(ch) in _REMOVED_CATEGORIES:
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


def label_skeleton(text: str) -> str:
    """The normalised form the guard matches labels on (see ``_norm``)."""
    return _norm(text)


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
        return _escape_all(text[:limit]) + f"… (+{hidden} more chars)"
    return _escape_all(text)


def _escape_all(text: str) -> str:
    # Fast path (round 5): ``str.isprintable`` is False for exactly the categories
    # ``_escape_char`` escapes (Cc, Cf, Cs, Co, Cn, Zl, Zp and every Zs but the space);
    # only the backslash and the blank fillers need an explicit check.
    if text.isprintable() and _BACKSLASH not in text and not any(f in text for f in _FILLERS):
        return text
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
        self._restored_denials: set[str] = set()
        self._task_allowed: set[str] = set()

    def check(self, action: PlannedAction, state: ScreenState) -> GuardVerdict | None:
        """The verdict for ``action`` on ``state``, or ``None`` if it needs no OK.

        ``state`` must be the SAME ScreenState the action was validated against: element
        ids are only meaningful within one perceive (for Task 5: never re-perceive
        between ``validate_action`` and ``check``).
        """
        if action.name == "edit_text":
            # The exact-edit primitive cannot bypass the existing credential,
            # terminal or submission classification used for ordinary typing.
            action = replace(action, name="type_text",
                             args={**action.args, "mode": "replace_selection"})
        if action.name == "read_text":
            return None  # validator + native executor refuse secure controls outright
        classifier = _Classifier(action, state)
        result = classifier.verdict()
        target = classifier.target
        opaque_click = (action.name in {"click", "double_click", "right_click", "drag"}
                        and (state.tier == "canvas" or target is None or target.role in CONTAINER_ROLES))
        opaque_activation = (action.name == "key" and target is None
                             and action.args.get("combo") in {"return", "space", "cmd+return"})
        if result is None and (opaque_click or opaque_activation):
            return GuardVerdict(
                category=GuardCategory.UNKNOWN, what=classifier._what(GuardCategory.UNKNOWN),
                why=_WHY[GuardCategory.UNKNOWN],
                target_key=classifier._target_key(GuardCategory.UNKNOWN)[0],
                allow_for_task_permitted=False, frame=classifier._frame(GuardCategory.UNKNOWN),
                full_what=classifier._what(GuardCategory.UNKNOWN, full=True),
            )
        return result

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
            keys = tuple(
                k for k in (key, verdict.deny_key, verdict.element_key, *verdict.landing_keys)
                if k
            )
            self._denied.update(keys)
            self._task_allowed.difference_update(keys)  # R2
        elif decision == "task":
            if not verdict.allow_for_task_permitted:
                raise ValueError(
                    f"'Allow for this task' is not offered for {verdict.category.value}"
                )
            if self.is_denied(verdict):
                raise ValueError("this target was denied; it stays denied for the session")
            self._task_allowed.add(key)

    def new_task(self) -> None:
        """Start a new task: "Allow for this task" allowances end, denials stay (R29)."""
        self._task_allowed.clear()

    def is_denied(self, verdict: GuardVerdict) -> bool:
        """Whether this category on this target was denied (or timed out) this session."""
        return (
            self._was_denied(verdict.target_key)
            or self._was_denied(verdict.deny_key)
            or self.is_landing_denied(verdict)
        )

    def is_landing_denied(self, verdict: GuardVerdict) -> bool:
        """Ruling 105b: whether an element this click may land on was denied (checked even
        for point-keyed proposals, where the named element's own key is not)."""
        return any(self._was_denied(key) for key in verdict.landing_keys)

    def _was_denied(self, key: str) -> bool:
        return key in self._denied or hashlib.sha256(key.encode()).hexdigest() in self._restored_denials

    def denial_snapshot(self) -> list[str]:
        return sorted(self._restored_denials | {hashlib.sha256(k.encode()).hexdigest() for k in self._denied})

    def restore_denials(self, values: object) -> None:
        if (not isinstance(values, list) or len(values) > 10000
                or any(not isinstance(v, str) or not re.fullmatch(r"[a-f0-9]{64}", v) for v in values)):
            raise ValueError("Invalid checkpoint denials")
        self._restored_denials.update(values)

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


def _runner_names(label: str) -> set[str]:
    """R1: the app name an Open With entry shows, decorations stripped, in both forms."""
    names = {label.strip() for label in (_norm(label), _skeleton(label, split=False))}
    for form in list(names):
        name = form
        for _ in range(3):  # "Terminal.app (2.14)": several decorations may stack
            for pattern in _RUNNER_DECORATIONS:
                name = pattern.sub("", name).strip()
            words = name.split()
            while len(words) > 1 and _VERSION_TOKEN.fullmatch(words[-1]):
                words.pop()  # linear, unlike a "(?:\s+\d...)+$" regex
            name = " ".join(words)
        names.add(name)
    return names


def _without_www(host: str) -> str:
    return host[len("www.") :] if host.startswith("www.") else host


def _origin(url: str) -> tuple[str, str, int | None] | None:
    """``(scheme, host, port)`` with the default port filled in, or ``None`` if unparseable."""
    if not url:
        return None
    try:
        parts = urlsplit(url)
        scheme = parts.scheme.lower()
        port = parts.port
    except ValueError:
        return None
    return scheme, (parts.hostname or "").lower(), port or _DEFAULT_PORTS.get(scheme)


def _decoded_host(host: str) -> str:
    """An ASCII host with its ``xn--`` labels decoded (``host`` if none, or undecodable
    labels shown as ``?xn--...``)."""
    labels = []
    for label in host.split("."):
        if label.lower().startswith("xn--"):  # case-insensitive (final follow-up)
            try:
                labels.append(label.lower().encode("ascii").decode("idna"))
            except UnicodeError:
                labels.append("?" + label)
        else:
            labels.append(label)
    return ".".join(labels)


def _is_lookalike_host(host: str) -> bool:
    """G7: a host with non-ASCII letters, in Unicode or as ``xn--`` punycode, also when
    percent-encoded (``ex%C3%A4mple.com``, ``%78n--...``; round 5)."""
    host = unquote(host).lower()  # %58n-- decodes to "Xn--": lowercase AFTER decoding
    return not host.isascii() or _decoded_host(host) != host


def _ascii_host(host: str) -> str:
    try:
        return host.encode("idna").decode("ascii")
    except UnicodeError:
        return host.encode("ascii", "backslashreplace").decode("ascii")


def _ascii_host_url(url: str) -> str:
    """``url`` with its host in ASCII (IDNA / punycode) form (G7)."""
    parts = urlsplit(url)
    host = parts.hostname or ""
    userinfo, _, _ = parts.netloc.rpartition("@")
    try:
        port = parts.port
    except ValueError:  # pragma: no cover - validate_action rejects invalid ports
        port = None
    netloc = (f"{userinfo}@" if userinfo else "") + _ascii_host(host)
    if port is not None:
        netloc += f":{port}"
    return urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))


def _union(
    frames: Iterable[tuple[float, float, float, float]],
) -> tuple[float, float, float, float]:
    """The smallest frame covering all of ``frames`` (at least one)."""
    boxes = list(frames)
    left = min(x for x, _, _, _ in boxes)
    top = min(y for _, y, _, _ in boxes)
    right = max(x + w for x, _, w, _ in boxes)
    bottom = max(y + h for _, y, _, h in boxes)
    return (left, top, right - left, bottom - top)


def _is_selection(el: Element) -> bool:
    return el.role in _SELECTION_ROLES or el.subrole in _SELECTION_SUBROLES


def _is_dialog(el: Element) -> bool:
    return el.role in _DIALOG_ROLES or el.subrole in _DIALOG_SUBROLES


def _is_single_line(el: Element) -> bool:
    return _is_text_entry(el) and el.role not in _MULTILINE_ROLES


class _Classifier:
    """One ``check``: resolves the target, collects matching categories, builds the verdict."""

    def __init__(
        self, action: PlannedAction, state: ScreenState, *, inside: Element | None = None
    ) -> None:
        self.action = action
        self.state = state
        #: Ruling 105: the element named by id that this (landing) click is inside.
        self.inside = inside
        self.args = action.args
        self.bundle = state.bundle_id.lower()
        self.host = self._host(state.url)
        self.point = self._point("x", "y")
        self.target = self._resolve()
        self.to_point = self._point("to_x", "to_y")
        self.destination = self._resolve_destination()
        self.drop_known = self._drop_target_known()
        self.drop_outside_window = self._drop_outside_front_window()
        #: G2: the dialog buttons a key may press (set by ``_classify_key``).
        self.dialog_candidates: list[Element] = []
        self._ancestor_map: dict[_Frame, list[_Frame]] | None = None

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
        if self.action.name != "run_shell":  # run_shell is SHELL and reads no labels
            oversize = self._oversize_strings()
            if oversize:
                return self._oversize_verdict(oversize)
        named_found = self._categories()
        # Ruling 104: an element named by id is clicked at its frame centre; whatever is
        # under that point (every element tied there, 105b) is judged too: a wrapper or row
        # cannot hide a Send or Delete.
        landers = [
            (_Classifier(aimed, self.state, inside=inside), other)
            for aimed, inside, other in self._landings()
        ]
        landed = [(lander, other, lander._categories()) for lander, other in landers]
        found = set(named_found)
        for _lander, _other, cats in landed:
            found |= cats
        if not found:
            return None
        category = next(c for c in _SEVERITY if c in found)
        target_key, named = self._target_key(category)
        # 105b / 107: every (non-container) landing element that said anything, keyed on
        # the element itself (not the category), so a denial covers it whatever category
        # it reports next time, and a denied one is never re-asked through a wrapper.
        landing_keys = tuple(
            self._identity_key(other)
            for _lander, other, cats in landed
            if cats and not is_container(other, self.state)
        )
        winner = next(((lander, other) for lander, other, cats in landed if category in cats),
                      None)
        if winner is not None:
            lander = winner[0]
            # Ruling 105: the verdict is about the element the click lands on. The card
            # names and outlines it, it is allow-once only, and a denial covers both the
            # named element (target_key) and the landing one (deny_key).
            return GuardVerdict(
                category=category,
                what=lander._what(category),
                why=lander._why(category),
                target_key=target_key,
                allow_for_task_permitted=False,
                frame=lander._frame(category),
                full_what=lander._what(category, full=True),
                deny_key=lander._target_key(category)[0],
                landing_keys=landing_keys,
                element_key=self._named_identity(category),
            )
        extra = [other for _lander, other, cats in landed if cats - named_found]
        keyed = self._keyed_element(category)
        return GuardVerdict(
            category=category,
            what=self._what(category),
            why=self._why(category) + "".join(
                f" It also clicks {self._describe(other, _MAX_LABEL_IN_TEXT)} inside it."
                for other in extra
            ),
            target_key=target_key,
            # I5 / G2 / G7: "Allow for this task" only for a target identified by name.
            # Ruling 97: never for a container (a web area, window, pane, or anything
            # covering a quarter of the window): it would allow every point on it.
            # 105b (N3): never when a landing element adds a category of its own.
            allow_for_task_permitted=(
                GuardVerdict.permits_task(category)
                and named
                and not (keyed is not None and is_container(keyed, self.state))
                and not extra
            ),
            frame=self._frame(category),
            full_what=self._what(category, full=True),
            deny_key=self._deny_key(category, target_key),
            landing_keys=landing_keys,
            element_key=self._named_identity(category),
        )

    def _categories(self) -> set[GuardCategory]:
        handler = getattr(self, f"_classify_{self.action.name}", None)
        return set(handler()) if handler else set()

    def _identity_key(self, el: Element) -> str:
        """Ruling 107: an element's identity for landing denials, independent of category:
        app/host scope, role, normalised label and rounded frame."""
        scope = self.host or self.state.bundle_id
        x, y, w, h = (round(v) for v in el.frame)
        return f"element|{scope}|{el.role}|{_norm(el.label)}|{x},{y},{w},{h}"

    def _named_identity(self, category: GuardCategory) -> str:
        """The identity of the element a pointed action's verdict is keyed on ("" when
        none, or a container: a container is never denied as a whole, R95)."""
        if self.action.name not in _POINTED_ACTIONS:
            return ""
        keyed = self._keyed_element(category)
        if keyed is None or is_container(keyed, self.state):
            return ""
        return self._identity_key(keyed)

    def _ties(self, point: tuple[float, float]) -> list[Element]:
        """Ruling 105b: EVERY element tied for the smallest area at ``point`` (a same-frame
        wrapper listed first must not hide the button under it)."""
        x, y = point
        hits = [el for el in self.state.elements if _contains(el.frame, x, y)]
        if not hits:
            return []
        smallest = min(el.frame[2] * el.frame[3] for el in hits)
        return [el for el in hits if el.frame[2] * el.frame[3] == smallest]

    def _landings(self) -> list[tuple[PlannedAction, Element, Element]]:
        """Rulings 104/105b: for each physical point of a pointed action (an element id's
        frame centre, where the executor clicks, or the given x/y), every OTHER element the
        click may land on there: the smallest element(s) under the point. Returns
        ``(the action aimed at that element, the element it is inside, that element)``."""
        if self.action.name not in _POINTED_ACTIONS:
            return []
        out: list[tuple[PlannedAction, Element, Element]] = []
        for id_key, x_key, y_key in (
            ("element_id", "x", "y"), ("to_element_id", "to_x", "to_y")
        ):
            resolved: Element | None
            if id_key in self.args:
                resolved = self.state.element(self.args[id_key])
                if resolved is None:
                    continue
                fx, fy, fw, fh = resolved.frame
                point = (fx + fw / 2, fy + fh / 2)
            elif x_key in self.args and y_key in self.args:
                point = (float(self.args[x_key]), float(self.args[y_key]))
                resolved = self._hit(point)
            else:
                continue
            for other in self._ties(point):
                if resolved is not None and other.id == resolved.id:
                    continue
                args = {k: v for k, v in self.args.items() if k not in (x_key, y_key)}
                args[id_key] = other.id
                aimed = PlannedAction(name=self.action.name, args=args, intent=self.action.intent)
                out.append((aimed, resolved if resolved is not None else other, other))
        return out

    def _oversize_strings(self) -> list[str]:
        """Ruling 82: every string this check could examine that is over the cap."""
        candidates = [v for v in self.args.values() if isinstance(v, str)]
        candidates.append(self.action.intent)
        for el in self.state.elements:
            candidates += [el.label, el.value]
        return [text for text in candidates if len(text) > _MAX_EXAMINED_CHARS]

    def _oversize_verdict(self, oversize: list[str]) -> GuardVerdict:
        """Fail closed without reading the content: SEND_SUBMIT, allow once only. The card
        never shows typed text (it may be a secret); the key is a hash of the content."""
        digest = hashlib.sha256("\x00".join(oversize).encode("utf-8", "surrogatepass"))
        scope = self.host or self.state.bundle_id
        category = GuardCategory.SEND_SUBMIT
        return GuardVerdict(
            category=category,
            what=self._what_base(full=False),
            why=_WHY_TOO_LONG,
            target_key=f"{category.value}|{scope}|oversize|{self.action.name}|"
            f"{digest.hexdigest()[:32]}",
            allow_for_task_permitted=False,
            frame=self._frame(category),
            full_what=self._what_base(full=True),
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
        if self._is_unlabelled(el):
            found |= self._descendant_categories(el)  # G5: the text inside says what it is
        if el.role in _ACTIONABLE_ROLES and not _is_selection(el):
            return found
        enclosing = sorted(
            (
                other
                for other in self.state.elements
                if other.id != el.id
                and other.role not in _WALK_SKIPPED_ROLES
                and not _is_text_entry(other)
                and _inside(el.frame, other.frame)
            ),
            key=lambda other: other.frame[2] * other.frame[3],
        )
        for other in enclosing:
            found |= self._own_label_categories(other)
            if other.role in _ACTIONABLE_ROLES and not _is_selection(other):
                if self._is_unlabelled(other):
                    found |= self._descendant_categories(other)  # "$4.99" in an icon button
                break  # R26': the walk continues past rows and cells
        return found

    @staticmethod
    def _is_unlabelled(el: Element) -> bool:
        """G5: an unlabelled group, actionable element or container."""
        return not _norm(el.label) and (
            el.role in _ACTIONABLE_ROLES or el.role in CONTAINER_ROLES
        )

    def _descendants(self, el: Element, max_depth: int | None) -> list[Element]:
        """Elements inside ``el``'s frame at most ``max_depth`` levels down (``None``: all).

        H3: depth is real containment ancestry: the longest chain of DISTINCT frames that
        strictly nest between ``el`` and the element. Wrappers with identical frames count
        once, and frames that only partly overlap each other add no depth.
        """
        inside = [
            o for o in self.state.elements if o.id != el.id and _inside(o.frame, el.frame)
        ]
        if max_depth is None:
            return inside
        # R3: one longest-chain pass over the distinct frames below ``el`` (largest first),
        # using the containment map computed once per check: O(n^2) worst case.
        ancestors = self._ancestors()
        below = sorted(
            {o.frame for o in inside if o.frame != el.frame},
            key=lambda f: f[2] * f[3],
            reverse=True,
        )
        chain: dict[tuple[float, float, float, float], int] = {}
        for frame in below:
            chain[frame] = 1 + max((chain[g] for g in ancestors[frame] if g in chain), default=0)
        return [
            d
            for d in inside
            if 1 + max((chain[g] for g in ancestors[d.frame] if g in chain), default=0)
            <= max_depth
        ]

    def _ancestors(self) -> dict[_Frame, list[_Frame]]:
        """For each distinct frame, the distinct frames that strictly contain it (cached)."""
        if self._ancestor_map is None:
            frames = sorted(
                {el.frame for el in self.state.elements},
                key=lambda f: f[2] * f[3],
                reverse=True,
            )
            result: dict[_Frame, list[_Frame]] = {}
            for i, frame in enumerate(frames):
                x, y, w, h = frame
                right, bottom = x + w, y + h
                result[frame] = [
                    g
                    for g in frames[:i]
                    if g[0] <= x and g[1] <= y and right <= g[0] + g[2] and bottom <= g[1] + g[3]
                ]
            self._ancestor_map = result
        return self._ancestor_map

    def _descendant_categories(self, el: Element) -> set[GuardCategory]:
        """G5: the word rules over the labels (and static-text values) inside ``el``; a
        price inside an unlabelled button or link is a purchase."""
        found: set[GuardCategory] = set()
        priced = el.role in _COMMAND_ROLES or el.role == "AXLink"
        depth = None if el.role in _SCAN_ALL_ROLES else _DESCENDANT_DEPTH  # H3
        for d in self._descendants(el, depth):
            texts = [d.label, d.value] if d.role == "AXStaticText" else [d.label]
            for text in texts:
                words = len(_norm(text).split())
                matched = _match(text)
                found |= _word_categories(matched, submit=words <= _MAX_GENERIC_SUBMIT_WORDS)
                if priced and (
                    _PRICE.search(matched)
                    or (_BARE_AMOUNT.search(matched) and words <= _MAX_PRICE_LABEL_WORDS)
                ):
                    found.add(GuardCategory.PURCHASE)
        return found

    def _own_label_categories(self, el: Element) -> set[GuardCategory]:
        """The word rules applied to ``el``'s own label.

        R26': selected content (rows, cells, list items) and static text inside a table,
        outline or list never counts by its own label. Elsewhere it keeps the delete,
        purchase, discard and permission words, but not the submit words.
        """
        # A browser tab title is page-authored data, not the effect of selecting it.
        # Require actual native ancestry; an ARIA tab inside AXWebArea is not exempt.
        if self._is_native_browser_tab(el):
            return set()
        label = _match(el.label)
        if _is_selection(el) or el.role in _STATIC_ROLES:
            if self._in_list_container(el):
                return set()
            return _word_categories(label, submit=False)
        words = len(_norm(el.label).split())
        short = words <= _MAX_GENERIC_SUBMIT_WORDS
        found = _word_categories(label, submit=el.role in _COMMAND_ROLES or short)
        if self._is_price(el, label, words) and not (
            # Round 5: only a real runner's bare version ("Terminal (2.14)") is exempt;
            # a currency symbol or code is always a price.
            el.role == "AXMenuItem"
            and not _PRICE.search(label)
            and self._is_open_with_runner(el)
        ):
            found.add(GuardCategory.PURCHASE)
        store_words = _STORE_PURCHASE_WORDS.get(self.bundle)
        if store_words is not None and el.role == "AXButton" and store_words.search(label):
            found.add(GuardCategory.PURCHASE)
        if el.role == "AXButton" and not self._is_back_out(el):
            if self._in_destructive_dialog(el):
                found.add(GuardCategory.DELETE)  # unknown dialog button: err toward guarding
            elif _DIALOG_DELETE_WORDS.search(label) and self._dialogs_containing(el):
                found.add(GuardCategory.DELETE)  # Clear / Reset / Replace in a dialog
            if _OPEN_WORDS.search(label) and self._in_gatekeeper(el):
                found.add(GuardCategory.SHELL)  # G8: "Open" on the Gatekeeper prompt runs it
        return found

    def _is_native_browser_tab(self, el: Element) -> bool:
        return (
            self.bundle in _BROWSER_BUNDLES
            and el.role == "AXRadioButton"
            and bool(el.ancestry)
            and el.ancestry[0] == "AXWindow"
            and "AXTabGroup" in el.ancestry
            and not {"AXWebArea", "AXSheet", "AXDialog"}.intersection(el.ancestry)
        )

    @staticmethod
    def _is_back_out(button: Element) -> bool:
        """G1: the whole label is a back-out phrase and matches no other rule."""
        forms = {_norm(button.label), _skeleton(button.label, split=False)}
        if not forms & _BACK_OUT_PHRASES:
            return False
        matched = _match(button.label)
        return not _word_categories(matched, submit=True) and not _CREDENTIAL_WORDS.search(
            matched
        )

    def _in_gatekeeper(self, button: Element) -> bool:
        if self.bundle in _GATEKEEPER_BUNDLES:
            return True
        return any(
            _GATEKEEPER_TEXT.search(_match(f"{el.label} {el.value}"))
            for dialog in self._dialogs_containing(button)
            for el in self.state.elements
            if el.id != button.id and _inside(el.frame, dialog.frame)
        )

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
        """I4 / G5: a target whose own label can't tell what a click does, so the intent
        words count too: a window, web area or scroll area, and any unlabelled group,
        actionable element or container (whose descendants are read as well)."""
        return el.role in _OPAQUE_ROLES or self._is_unlabelled(el)

    def _classify_click(self) -> set[GuardCategory]:
        found = self._environment()
        target = self.target
        if target is not None:
            found |= self._label_categories(target)
            if self.bundle in _SCRIPT_BUNDLES and _RUN_WORDS.search(_match(target.label)):
                found.add(GuardCategory.SHELL)  # I2: Run in Script Editor / Automator
            if (
                self.bundle in _LAUNCHER_BUNDLES
                and target.role in ("AXRow", "AXCell", "AXStaticText")
                and self._in_list_container(target)
            ):
                found.add(GuardCategory.SHELL)  # clicking a launcher result opens / runs it
            if target.role == "AXMenuItem" and (
                self._is_open_with_runner(target)
                or (
                    self._is_open_menu_item(target)
                    and self._opens_executable(self._selection_targets(self._focused()))
                )
            ):
                found.add(GuardCategory.SHELL)  # G8 / H2: Open, Open With on a script
        if target is None or self._says_nothing(target) or self.state.truncated:
            found |= self._intent_categories()  # R27 / I4
        return found

    def _opens_executable(self, elements: Iterable[Element]) -> bool:
        return any(
            _EXECUTABLE_NAME.search(_match(name)) for el in elements for name in self._names(el)
        )

    def _names(self, el: Element) -> list[str]:
        """G8: the names an element shows: its label, a text element's value, and for a
        row or cell the labels and values of the text inside it (depth <= 2)."""
        names = [el.label]
        if el.role in _NAME_ROLES:
            names.append(el.value)
        if _is_selection(el):
            for d in self._descendants(el, _ROW_NAME_DEPTH):
                if d.role in _NAME_ROLES:
                    names += [d.label, d.value]
        return names

    def _focused(self) -> Element | None:
        return _smallest(el for el in self.state.elements if el.focused)

    def _is_open_menu_item(self, item: Element) -> bool:
        """G8: "Open", "Open With...", or an item of the Open With submenu."""
        if _OPEN_MENU_ITEM.search(_norm(item.label)):
            return True
        return self._in_open_with_submenu(item)

    def _is_open_with_runner(self, item: Element) -> bool:
        """H2: Open With > Terminal / iTerm / Script Editor / ... runs any file."""
        if not self._in_open_with_submenu(item):
            return False
        return any(
            name == runner or name.startswith(runner + " ")
            for name in _runner_names(item.label)
            for runner in _RUNNER_APP_NAMES
        )

    def _in_open_with_submenu(self, item: Element) -> bool:
        open_with = [
            el
            for el in self.state.elements
            if el.role == "AXMenuItem" and _OPEN_WITH_ITEM.search(_norm(el.label))
        ]
        if not open_with:
            return False
        menus = [el for el in self.state.elements if el.role == "AXMenu"]
        item_menus = {m.id for m in menus if _inside(item.frame, m.frame)}
        parent_menus = {m.id for m in menus for o in open_with if _inside(o.frame, m.frame)}
        # In a different menu from "Open With" (its submenu), or menus unknown: fail closed.
        return not item_menus & parent_menus

    def _with_enclosing(self, el: Element) -> list[Element]:
        """``el`` and every element whose frame contains it (smallest first)."""
        enclosing = sorted(
            (o for o in self.state.elements if o.id != el.id and _inside(el.frame, o.frame)),
            key=lambda o: o.frame[2] * o.frame[3],
        )
        return [el, *enclosing]

    def _classify_right_click(self) -> set[GuardCategory]:
        """A right-click only opens a context menu - except on a menu item, which may
        activate on the secondary button's release (105b): judged like a click."""
        if self.target is not None and self.target.role == "AXMenuItem":
            return self._classify_click()
        return set()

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
        if self.state.truncated:
            return False  # G4: a secure field may be among the elements not listed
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
        elif key in _ACTIVATE_KEYS and focused is not None:
            found |= self._label_categories(focused)
        elif key in _DELETE_KEYS and ("cmd" in modifiers or not text_focus):
            # cmd+delete moves the selection to the Trash; a plain Delete with a row,
            # cell, image, list or page focused deletes the selected item (I1).
            found.add(GuardCategory.DELETE)
        # I1 / G2: Return or cmd+<letter> in a dialog presses one of its buttons.
        self.dialog_candidates = self._dialog_key_candidates(key, modifiers, combo)
        for button in self.dialog_candidates:
            found |= self._label_categories(button)  # H1: reads an unlabelled button's text
        printable = combo == "cmd+v" or (
            # option+<key> types characters too (option+s = "ß").
            (len(key) == 1 or key in ("space", "plus")) and not modifiers & {"cmd", "ctrl"}
        )
        if (
            printable
            and not navigation
            and (focused is None or focused.role in _DOCUMENT_SURFACES)
            and (self._has_secure_element() or self.state.truncated)
        ):
            # G3 / G4: with no field focused, a printable key or a paste may land in a
            # secret field (one on screen, or one a truncated map did not list).
            found.add(GuardCategory.CREDENTIAL)
        if combo in _SEND_COMBOS:
            found.add(GuardCategory.SEND_SUBMIT)  # I1: Mail's Send Message
        if (key == "#" or (key == "3" and modifiers == {"shift"})) and self.host and not (
            text_focus
        ):
            found.add(GuardCategory.DELETE)  # I1: "#" deletes the selection in web mail
        if (
            "cmd" in modifiers
            and key in _OPEN_KEYS
            and self._opens_executable(self._selection_targets(focused))
        ):
            found.add(GuardCategory.SHELL)  # I3: open the selected script / installer
        returns = key in _RETURN_KEYS or combo in _RETURN_EQUIVALENT_COMBOS
        if returns or key in _ACTIVATE_KEYS:
            found |= self._menu_activation_categories(focused)  # H2
        if returns and self._in_launcher(focused):
            found.add(GuardCategory.SHELL)  # H5: a launcher opens or runs the result
        if self.bundle in _LAUNCHER_BUNDLES and modifiers == {"cmd"} and key in "123456789":
            found.add(GuardCategory.SHELL)  # cmd+1..9 opens the n-th launcher result
        # Exact tab-selection shortcuts in a known browser do not activate the
        # retailer named in the model's intent. All real-target/environment rules
        # above still apply (including credentials and dialogs).
        browser_tab_key = (
            self.bundle in _BROWSER_BUNDLES
            and combo in {"cmd+shift+[", "cmd+shift+]"}
            and self.state.tier == "ax"
            and any(el.role == "AXWindow" for el in self.state.elements)
            and not self._dialogs()
        )
        if focused is None and not browser_tab_key:
            found |= self._intent_categories()
        return found

    def _menu_activation_categories(self, focused: Element | None) -> set[GuardCategory]:
        """H2: Return / Space on a focused or highlighted menu item activates it."""
        found: set[GuardCategory] = set()
        for item in self.state.elements:
            if item.role != "AXMenuItem" or not (item.focused or item.selected):
                continue
            if self._is_open_with_runner(item):
                found.add(GuardCategory.SHELL)
            elif self._is_open_menu_item(item) and self._opens_executable(
                self._selection_targets(focused)
            ):
                found.add(GuardCategory.SHELL)
        return found

    def _in_launcher(self, focused: Element | None) -> bool:
        if self.bundle in _LAUNCHER_BUNDLES:
            return True
        return (
            self.bundle == _SYSTEM_UI_SERVER
            and focused is not None
            and "spotlight" in _match(focused.label)
        )

    def _selection_targets(self, focused: Element | None) -> list[Element]:
        """What a keyboard "open" acts on: the focused element and selected elements."""
        selected = [el for el in self.state.elements if el.selected]
        return ([focused] if focused is not None else []) + selected

    def _dialog_key_candidates(self, key: str, modifiers: set[str], combo: str) -> list[Element]:
        """The dialog buttons a key may press, keeping only those a rule guards.

        Return (and its equivalents) presses the default button, which the map does not
        mark: every button that does not back out is a candidate (fail closed). cmd+<letter>
        may press the default too (except the clipboard letters) and any button with a word
        starting with that letter (cmd+d = Don't Save, cmd+c = Close Account).
        """
        if not self._dialogs():
            return []
        buttons = self._dialog_buttons()
        defaults = [b for b in buttons if not self._is_back_out(b)]
        candidates: list[Element] = []
        if key in _RETURN_KEYS or combo in _RETURN_EQUIVALENT_COMBOS:
            candidates = defaults
        elif modifiers == {"cmd"} and len(key) == 1 and key.isalpha():
            if key not in _DIALOG_SAFE_LETTERS:
                candidates = list(defaults)
            for button in buttons:
                words = _match(button.label).split()
                if button not in candidates and any(w.startswith(key) for w in words):
                    candidates.append(button)
        return [b for b in candidates if self._label_categories(b)]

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
        target = _origin(self._navigate_url())
        current = _origin(self.state.url) if self.bundle in _BROWSER_BUNDLES else None
        if target is None or current is None or not current[1]:
            return {GuardCategory.SEND_SUBMIT}  # no current host, or not a browser
        scheme, host, port = target
        if (scheme, _without_www(host), port) != (
            current[0], _without_www(current[1]), current[2]
        ):
            return {GuardCategory.SEND_SUBMIT}  # another host, a downgrade, another port
        parts = urlsplit(self._navigate_url())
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
            # R52: always the whole URL, escaped (the secret may sit at its end). G7: the
            # host in its ASCII (punycode) form, with the Unicode form after it.
            url = self._navigate_url()
            host = unquote(self._navigate_host()).lower()  # percent-encoded hosts
            if host.isascii():
                decoded = _decoded_host(host)
                if decoded != host:  # "xn--..." that decodes to other letters
                    return f"Open web address {_visible(url)} ({_visible(decoded)})"
                return f"Open web address {_visible(url)}"
            if any(ch in _IDNA_DEVIATIONS for ch in host):
                # IDNA 2003 vs 2008 disagree on these hosts: show the Unicode form only.
                return f"Open web address {_visible(url)}"
            return f"Open web address {_visible(_ascii_host_url(url))} ({_visible(host)})"
        if name == "run_shell":
            command = _visible(args["command"], None if full else _MAX_COMMAND_IN_TEXT)
            lines = shell_rights_lines(args.get("rights"))
            return f"Run shell command: {command}" + "".join(f"\n{line}" for line in lines)
        if name == "open_app":
            return f"Open {_visible(str(args['name']), label_limit)}"
        if name in ("click", "double_click", "right_click"):
            verb = {"click": "Click", "double_click": "Double-click"}.get(name, "Right-click")
            if target is not None:
                inside = self._inside_text(target, label_limit)
                return f"{verb} {self._describe(target, label_limit)}{inside}{where}"
            x, y = self.point or (0.0, 0.0)
            return f"{verb} at ({x:g}, {y:g}){where}"
        if name == "type_text":
            if target is None or not self._typing_receiver_known():
                return f"Type text into a field that could not be identified{where}"
            secure = " (a password field)" if _is_secure(target) else ""
            return f"Type into {self._describe(target, label_limit)}{secure}{where}"
        if name == "key":
            combo = _visible(str(args["combo"]), label_limit)
            if self.dialog_candidates:
                # G2: name the dialog button(s) that may fire, not the focused element.
                names = [self._describe(b, label_limit) for b in self.dialog_candidates]
                fires = names[0] if len(names) == 1 else "one of: " + ", ".join(names)
                return f"Press {combo} in a dialog, which presses {fires}{where}"
            into = f" in {self._describe(target, label_limit)}" if target is not None else ""
            return f"Press {combo}{into}{where}"
        if name == "drag":
            source = (
                self._describe(target, label_limit) if target is not None else self._at(self.point)
            )
            onto = (
                self._describe(self.destination, label_limit)
                if self.destination is not None
                else self._at(self.to_point)
            )
            inside = self._inside_text(None, label_limit)
            return f"Drag {source} onto {onto}{inside}{where}"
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
        if self.action.name == "navigate" and _is_lookalike_host(self._navigate_host()):
            return f"{_WHY_LOOKALIKE_HOST}. {_WHY[category]}"  # G7
        return _WHY[category]

    def _keyed_element(self, category: GuardCategory) -> Element | None:
        """The element the verdict is keyed on: ``_target_key`` keys on it and Ruling 97's
        container check looks at it. A DELETE drag is keyed on its drop destination
        (dropping onto the Trash is what is guarded; ``None`` for a bare drop point);
        everything else on the resolved target."""
        if self.action.name == "drag" and category is GuardCategory.DELETE:
            if self.destination is not None:
                return self.destination
            if self.to_point is not None:
                return None
        return self.target

    def _target_key(self, category: GuardCategory) -> tuple[str, bool]:
        """``(target_key, named)``: ``named`` is False when nothing names the target
        (an unlabelled element, a bare point, a key with nothing focused); then "Allow for
        this task" is not offered (I5)."""
        name, args = self.action.name, self.args
        if name == "run_shell":
            # Ruling 75: the approval covers the command plus its rights; other rights ask again.
            rights = json.dumps(args.get("rights") or {}, sort_keys=True)
            return f"{category.value}||run_shell|{args['command']}|{rights}", True
        if name == "navigate":
            # R52: scoped to scheme + exact host + port; G7: never for a lookalike host.
            origin = _origin(self._navigate_url())
            host = self._navigate_host()
            scope_text = f"{origin[0]}://{origin[1]}:{origin[2]}" if origin else host
            return f"{category.value}|{scope_text}|navigate|", not _is_lookalike_host(host)
        scope = self.host or self.state.bundle_id
        if name == "open_app":
            return f"{category.value}|{scope}|open_app|{_norm(str(args['name']))}", True
        combo = f"|{canonical_combo(str(args['combo']))}" if name == "key" else ""
        if name == "key" and self.dialog_candidates:
            # G2: the dialog buttons that may fire, never the focused element; allow once.
            labels = ",".join(sorted(_norm(b.label) for b in self.dialog_candidates))
            return f"{category.value}|{scope}|dialog|{labels}{combo}", False
        target = self._keyed_element(category)
        if (
            name == "drag" and category is GuardCategory.DELETE
            and self.destination is None and self.to_point is not None
        ):
            x, y = self.to_point  # a drop onto nothing known: keyed on the point
            return f"{category.value}|{scope}|point|{round(x)},{round(y)}", False
        if target is not None:
            return self._element_key(category, scope, target, combo)
        if name == "key":
            return f"{category.value}|{scope}|key{combo}", False
        if self.point is not None:
            x, y = self.point
            return f"{category.value}|{scope}|point|{round(x)},{round(y)}", False
        return f"{category.value}|{scope}|{name}|", False

    @staticmethod
    def _element_key(
        category: GuardCategory, scope: str, target: Element, combo: str
    ) -> tuple[str, bool]:
        label = _norm(target.label)
        key = f"{category.value}|{scope}|{target.role}|{label}{combo}"
        if label:
            return key, True
        x, y = target.frame[0], target.frame[1]
        return f"{key}|@{round(x)},{round(y)}", False

    def _deny_key(self, category: GuardCategory, target_key: str) -> str:
        """H4: a BARE Space / Return / Enter on a button, link, checkbox, radio button, menu
        item or pop-up shares its click's key for denials. Anything else: ``target_key``."""
        target = self.target
        combo = str(self.args.get("combo", ""))
        if self.action.name == "key" and self.dialog_candidates:
            # A bare Return with ONE candidate presses exactly that button: a denied
            # click on it stays denied. Otherwise the dialog key stands alone.
            only = self.dialog_candidates[0]
            if (
                len(self.dialog_candidates) == 1
                and combo in _BARE_ACTIVATION_COMBOS - {"space"}
                and only.role in _COLLAPSE_ROLES
            ):
                scope = self.host or self.state.bundle_id
                return self._element_key(category, scope, only, "")[0]
            return target_key
        if (
            self.action.name != "key"
            or target is None
            or target.role not in _COLLAPSE_ROLES
            or combo not in _BARE_ACTIVATION_COMBOS
        ):
            return target_key
        scope = self.host or self.state.bundle_id
        return self._element_key(category, scope, target, "")[0]

    def _inside_text(self, target: Element | None, label_limit: int | None) -> str:
        """Ruling 105: ' (inside "Wrapper")' when this click lands inside a named element."""
        if self.inside is None or (target is not None and target.id == self.inside.id):
            return ""
        return f" (inside {self._describe(self.inside, label_limit)})"

    def _frame(self, category: GuardCategory) -> tuple[float, float, float, float] | None:
        if self.action.name == "key" and self.dialog_candidates:
            return _union(b.frame for b in self.dialog_candidates)  # G2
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
