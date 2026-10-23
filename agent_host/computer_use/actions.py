# agent_host/computer_use/actions.py
"""The live computer-use action vocabulary: what the model may call, and the gate every
call passes before anything reaches the Mac app.

* ``function_declarations`` is the tool list given to the model (flat JSON Schema, passed
  through as ``parameters_json_schema`` by ``gemini_client``).
* ``validate_action`` checks one function call against the most recent ``ScreenState`` and
  returns a ``PlannedAction`` or raises ``InvalidAction`` with a reason the model can read.
* ``to_payload`` builds the ``act`` ActionPayload of ``docs/computer-use-live-protocol.md``
  (section C3) from the validated fields only.

The model is an untrusted principal: unknown actions and unknown argument names are
refused, element ids must exist in the screen state the model was shown, coordinates must
be on screen and justified, and ``navigate`` only opens plain web URLs.

Ring rule: standard library plus ``screen_state`` only.
"""

import copy
import math
import re
import unicodedata
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlsplit

from agent_host.computer_use.screen_state import Element, ScreenState
from agent_host.computer_use.targets import resolve_selector, validate_expectation
from agent_host.computer_use.action_plan import validate_plan
from agent_host.computer_use.privacy import sensitive_label

ACTION_NAMES = (
    "click",
    "double_click",
    "right_click",
    "type_text",
    "select_text",
    "key",
    "scroll",
    "drag",
    "open_app",
    "focus_window",
    "navigate",
    "run_shell",
    "wait",
    "ask_user",
    "done",
    "set_plan",
    "remember",
    "recall",
    "complete_step",
    "read_text",
    "edit_text",
    "observe",
    "sequence",
)

#: Handled inside the backend; never sent to the app (protocol C3).
BACKEND_ONLY_ACTIONS = frozenset({"ask_user", "done", "set_plan", "remember", "recall", "complete_step", "observe", "sequence"})

#: The task-notebook calls. A reply may hold several of them ahead of its one real action
#: (A4); the session applies them first, in order, through one code path.
NOTEBOOK_ACTIONS = frozenset({"set_plan", "remember", "recall", "complete_step"})

TYPE_MODES = ("insert", "replace_selection", "replace_all")
SCROLL_DIRECTIONS = ("up", "down", "left", "right")
DEFAULT_SCROLL_AMOUNT = 3
MAX_SCROLL_AMOUNT = 50
MAX_WAIT_MS = 10_000
#: Ruling 66: at most this many UTF-16 code units of typed text per action (the Swift
#: executor enforces the same cap).
MAX_TYPE_TEXT_UNITS = 10_000

# --- key vocabulary (R39) ---------------------------------------------------------------
# The ONLY key names a ``key`` combo may use. The Swift executor maps exactly these, so
# the guard and the executor can never disagree about which key a name means. Aliases
# are folded to the canonical name before the payload is built.

#: Modifier names, in any order before the one key.
KEY_MODIFIERS = ("cmd", "ctrl", "option", "shift", "fn")
_NAMED_KEYS = (
    "return", "keypad_enter", "tab", "space", "delete", "forward_delete", "escape",
    "home", "end", "pageup", "pagedown", "up", "down", "left", "right", "help",
    # "+" is the separator, so the plus key is spelled out.
    "plus",
    *(f"f{n}" for n in range(1, 21)),
)
#: Single printable ASCII characters (letters, digits, punctuation; US layout).
_CHARACTER_KEYS = tuple("abcdefghijklmnopqrstuvwxyz0123456789") + tuple(
    '`-=[]\\;\',./~!@#$%^&*()_{}|:"<>?'
)
#: Every key name a combo may end with.
KEY_NAMES = _NAMED_KEYS + _CHARACTER_KEYS
#: Accepted spellings and the canonical name each one becomes.
KEY_ALIASES = {
    "command": "cmd",
    "control": "ctrl",
    "opt": "option",
    "alt": "option",
    "enter": "return",
    "kp_enter": "keypad_enter",
    "esc": "escape",
    "backspace": "delete",
    "forwarddelete": "forward_delete",
    "page_up": "pageup",
    "page_down": "pagedown",
    "pgup": "pageup",
    "pgdn": "pagedown",
    "spacebar": "space",
}
_KEY_NAME_SET = frozenset(KEY_NAMES)


def canonical_combo(combo: str) -> str:
    """One spelling per key press: aliases folded, modifiers sorted, the key last.

    ``"Command + Shift + Enter"`` and ``"shift+cmd+return"`` both give
    ``"cmd+shift+return"``. Used to compare key presses (e.g. a denied one), never to
    validate them.
    """
    parts = [KEY_ALIASES.get(part, part) for part in
             (p.strip().lower() for p in str(combo).split("+")) if part]
    if not parts:
        return ""
    *modifiers, key = parts
    return "+".join([*sorted(set(modifiers)), key])


class InvalidAction(ValueError):
    """A function call that must not be executed. ``reason`` is shown to the model."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class PlannedAction:
    """A validated action.

    ``args`` holds the normalised arguments without ``intent`` (``why_coordinates`` is
    kept for the audit trail but never sent). ``expect_role`` / ``expect_label`` are the
    role and label of the ``element_id`` target in the screen state it was validated
    against; the app's pre-check refuses to act if the id now resolves to anything else
    (element ids are only meaningful within one perceive). ``expect_to_role`` /
    ``expect_to_label`` do the same for a ``drag`` destination ``to_element_id``.
    """

    name: str
    args: dict[str, Any]
    intent: str
    expect_role: str = ""
    expect_label: str = ""
    expect_to_role: str = ""
    expect_to_label: str = ""


# --- navigate URL policy (moved here from translate.py) -------------------------------

# ``navigate`` is handed to NSWorkspace.open on the Mac, which happily opens ANY
# registered URL scheme (file:, x-apple.systempreferences:, smb:, zoommtg:, javascript:
# in some browsers, ...). The model is untrusted, so only plain web URLs are allowed.
# The Swift executor enforces the same rule.
_ALLOWED_NAVIGATE_SCHEMES = frozenset({"http", "https"})
_URL_SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.\-]*:")


def normalize_navigate_url(raw: object) -> str | None:
    """Return a safe ``http(s)://host...`` URL, or None to refuse.

    A bare host ("example.com/path") gets ``https://``. Anything that already names a
    scheme must be http/https; an empty host is refused. Fail closed: ambiguous inputs
    like ``localhost:8080`` parse as a scheme and are refused.
    """
    if not isinstance(raw, str):
        return None
    url = raw.strip()
    if not url:
        return None
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in url):
        return None
    if not _URL_SCHEME_RE.match(url):
        url = "https://" + url
    try:
        parts = urlsplit(url)
        host = parts.hostname
    except ValueError:
        return None
    if parts.scheme.lower() not in _ALLOWED_NAVIGATE_SCHEMES:
        return None
    if not host or any(ch.isspace() for ch in host):
        return None
    return url


# --- declarations ---------------------------------------------------------------------

_INTENT = {
    "type": "string",
    "description": (
        "One short sentence for the user: what this step does and why "
        "(e.g. 'Open the File menu to find Export')."
    ),
}
_ELEMENT_ID = {
    "type": "integer",
    "description": (
        "Target element: an id (#n) from the latest element list. Prefer this over x/y."
    ),
}
_X = {
    "type": "number",
    "description": (
        "Target x in screen points (top-left origin). Only when no listed element fits; "
        "then why_coordinates is required."
    ),
}
_Y = {
    "type": "number",
    "description": "Target y in screen points (top-left origin). Use together with x.",
}
_WHY_COORDINATES = {
    "type": "string",
    "description": (
        "Required whenever x/y (or to_x/to_y) are used: why no listed element could be "
        "targeted instead."
    ),
}
_TARGET = {"element_id": _ELEMENT_ID, "x": _X, "y": _Y, "why_coordinates": _WHY_COORDINATES}


def _decl(name: str, description: str, props: dict[str, Any], required: tuple[str, ...]) -> dict:
    return {
        "name": name,
        "description": description,
        "parameters": {
            "type": "object",
            "properties": {"intent": _INTENT, **props},
            "required": ["intent", *required],
        },
    }


_DECLARATIONS: tuple[dict[str, Any], ...] = (
    _decl("click", "Left-click an element (or a point).", _TARGET, ()),
    _decl("double_click", "Double-click an element (or a point).", _TARGET, ()),
    _decl("right_click", "Right-click an element (or a point) to open its context menu.",
          _TARGET, ()),
    _decl(
        "type_text",
        "Type text into an element (or into the focused element when no target is given).",
        {
            **_TARGET,
            "text": {"type": "string", "description": "The exact text to type."},
            "mode": {
                "type": "string",
                "enum": list(TYPE_MODES),
                "description": (
                    "insert (default): at the caret; replace_selection: over the selected "
                    "text; replace_all: replace the element's whole value."
                ),
            },
        },
        ("text",),
    ),
    _decl(
        "select_text",
        "Select text inside a text element: give exactly one of match or range.",
        {
            "element_id": _ELEMENT_ID,
            "match": {
                "type": "string",
                "description": "Select the first occurrence of this literal text.",
            },
            "range": {
                "type": "array",
                "items": {"type": "integer"},
                "description": "[location, length] in UTF-16 code units of the value.",
            },
        },
        ("element_id",),
    ),
    _decl(
        "key",
        "Press a key or keyboard shortcut.",
        {
            "combo": {
                "type": "string",
                "description": (
                    "Modifiers (cmd, ctrl, option, shift, fn) then exactly one key, joined "
                    "by '+', e.g. 'cmd+s', 'cmd+shift+4', 'return', 'escape'. Keys: a "
                    "letter, digit or punctuation character, f1-f20, return, keypad_enter, "
                    "tab, space, delete (backspace), forward_delete, escape, home, end, "
                    "pageup, pagedown, up, down, left, right, help, plus."
                ),
            }
        },
        ("combo",),
    ),
    _decl(
        "scroll",
        "Scroll inside an element (or at a point).",
        {
            **_TARGET,
            "direction": {"type": "string", "enum": list(SCROLL_DIRECTIONS)},
            "amount": {
                "type": "integer",
                "minimum": 1,
                "maximum": MAX_SCROLL_AMOUNT,
                "description": f"Scroll steps (default {DEFAULT_SCROLL_AMOUNT}).",
            },
        },
        ("direction",),
    ),
    _decl(
        "drag",
        "Drag from an element (or point) to another element (or point).",
        {
            **_TARGET,
            "to_element_id": {"type": "integer", "description": "Destination element id."},
            "to_x": {"type": "number", "description": "Destination x (needs why_coordinates)."},
            "to_y": {"type": "number", "description": "Destination y (needs why_coordinates)."},
        },
        (),
    ),
    _decl(
        "open_app",
        "Launch or bring an application to the front.",
        {"name": {"type": "string", "description": "Application name, e.g. 'Notes'."}},
        ("name",),
    ),
    _decl(
        "focus_window",
        "Bring a window of an application to the front.",
        {
            "name": {"type": "string", "description": "Application name."},
            "title": {"type": "string", "description": "Window title (optional)."},
        },
        ("name",),
    ),
    _decl(
        "navigate",
        "Open a web page (http or https only) in the browser.",
        {"url": {"type": "string", "description": "An http:// or https:// URL."}},
        ("url",),
    ),
    _decl(
        "run_shell",
        "Run a bash command in the user's sandboxed shell (no network; writes only inside "
        "the user's allowed folders; cd and exports carry over within this task). Always "
        "asks the user first (Touch ID). Its output (secrets masked, at most 4000 "
        "characters) comes back in the step's history entry; editors, pagers and password "
        "prompts are not supported.",
        {"command": {"type": "string", "description": "The exact command line."}},
        ("command",),
    ),
    _decl(
        "wait",
        "Wait for the screen to settle (loading, animations).",
        {
            "ms": {
                "type": "integer",
                "minimum": 0,
                "maximum": MAX_WAIT_MS,
                "description": "Milliseconds to wait (at most 10000).",
            }
        },
        ("ms",),
    ),
    _decl(
        "ask_user",
        "Ask the user a question when the task is ambiguous or you are stuck.",
        {"question": {"type": "string", "description": "One clear question."}},
        ("question",),
    ),
    _decl(
        "done",
        "Finish the task. Only when the screen shows it is complete.",
        {
            "summary": {"type": "string", "description": "What was done, for the user."},
            "evidence": {
                "type": "string",
                "description": (
                    "What on the current screen proves the task is complete "
                    "(cite element ids or visible text)."
                ),
            },
        },
        ("summary", "evidence"),
    ),
    _decl("set_plan", "Add requirements/subgoals for a complex task. Existing steps are preserved.",
          {"steps": {"type": "array", "items": {"type": "string"}, "maxItems": 100}}, ("steps",)),
    _decl("remember", "Record a finding with its source before leaving the page. Notes never grant permission.",
          {"key": {"type": "string"}, "text": {"type": "string"}}, ("key", "text")),
    _decl("recall", "Read a previous finding in full using its notebook key.",
          {"key": {"type": "string"}}, ("key",)),
    _decl("complete_step", "Mark a plan step complete with an exact quote visible on the current screen.",
          {"step_id": {"type": "string"}, "evidence": {"type": "string"}}, ("step_id", "evidence")),
    _decl("read_text", "Read a bounded part of a native text control. Follow next_offset until complete; a changed revision invalidates earlier chunks.",
          {"element_id": _ELEMENT_ID, "offset": {"type": "integer"},
           "length": {"type": "integer"}}, ("element_id",)),
    _decl("edit_text", "Replace one unique exact match in a native text area, only at its last read revision. Readback verifies the edit, not disk saving. No canvas or rich-document flattening fallback.",
          {"element_id": _ELEMENT_ID, "revision": {"type": "string"},
           "match": {"type": "string"}, "text": {"type": "string"}},
          ("element_id", "revision", "match", "text")),
    _decl("observe", "Wait for an exact visible state, without another planning call or any input.",
          {"expect": {"type": "object", "properties": {k: {"type": "string"} for k in ("bundle", "window", "url", "text", "role", "label", "fullscreen")}},
           "timeout_ms": {"type": "integer"}}, ("expect",)),
    _decl("sequence", "Plan 2–5 navigation/read/form-typing steps with semantic selectors and an exact expectation after each. type_text steps may only insert or replace_all single-line text (no newline, return or tab) in a nonsecure field, so a form can be filled in one call. No submit keys or approvals can be batched. The queue is discarded at any uncertainty.",
          {"steps": {"type": "array", "items": {"type": "object", "properties": {
              "action": {"type": "string", "enum": ["click", "scroll", "read_text", "key", "type_text"]},
              "args": {"type": "object"}, "expect": {"type": "object"}}}}}, ("steps",)),
)

_SELECTOR_SCHEMA = {"type": "object", "properties": {
    **{k: {"type": "string"} for k in ("bundle", "window", "role", "label")},
    "ancestors": {"type": "array", "items": {"type": "string"}}},
    "required": ["bundle", "window", "role", "label"], "additionalProperties": False}
for _declaration in _DECLARATIONS:
    if _declaration["name"] in {"click", "double_click", "right_click", "type_text", "select_text", "scroll", "read_text", "edit_text"}:
        _declaration["parameters"]["properties"]["selector"] = _SELECTOR_SCHEMA
        _declaration["parameters"]["required"] = [k for k in _declaration["parameters"]["required"] if k != "element_id"]
    if _declaration["name"] == "sequence":
        _steps = _declaration["parameters"]["properties"]["steps"]
        _steps.update(minItems=2, maxItems=5)
        _steps["items"]["required"] = ["action", "args", "expect"]
        _steps["items"]["properties"]["args"] = {
            "type": "object", "properties": {
                "selector": _SELECTOR_SCHEMA,
                "combo": {"type": "string"},
                "direction": {"type": "string", "enum": ["up", "down", "left", "right"]},
                "amount": {"type": "integer"},
                "offset": {"type": "integer"}, "length": {"type": "integer"},
                "text": {"type": "string", "description": "type_text only: single-line text; no newline, return or tab."},
                "mode": {"type": "string", "enum": ["insert", "replace_all"], "description": "type_text only (default insert)."},
            }, "additionalProperties": False,
        }
        _steps["items"]["properties"]["expect"] = {
            "type": "object", "properties": {
                k: {"type": "string"} for k in ("bundle", "window", "url", "text", "role", "label", "fullscreen")
            }, "additionalProperties": False,
        }


def function_declarations() -> list[dict]:
    """The model's tool list, one declaration per ``ACTION_NAMES`` entry (fresh copies)."""
    return copy.deepcopy(list(_DECLARATIONS))


_ALLOWED_ARGS: dict[str, frozenset[str]] = {
    decl["name"]: frozenset(decl["parameters"]["properties"]) for decl in _DECLARATIONS
}

#: ActionPayload fields each action sends (``type`` and ``expect_*`` are added by
#: ``to_payload``).
_PAYLOAD_FIELDS: dict[str, tuple[str, ...]] = {
    "click": ("element_id", "x", "y"),
    "double_click": ("element_id", "x", "y"),
    "right_click": ("element_id", "x", "y"),
    "type_text": ("element_id", "x", "y", "text", "mode"),
    "select_text": ("element_id", "match", "range"),
    "key": ("combo",),
    "scroll": ("element_id", "x", "y", "direction", "amount"),
    "drag": ("element_id", "x", "y", "to_element_id", "to_x", "to_y"),
    "open_app": ("name",),
    "focus_window": ("name", "title"),
    "navigate": ("url",),
    "run_shell": ("command", "rights"),
    "wait": ("ms",),
    "read_text": ("element_id", "offset", "length"),
    "edit_text": ("element_id", "revision", "match", "text"),
}


# --- validation -----------------------------------------------------------------------


def validate_action(name: str, args: dict, state: ScreenState) -> PlannedAction:
    """Validate one model function call against ``state`` (the screen the model saw).

    Raises ``InvalidAction`` for an unknown action or argument, a missing/blank
    ``intent``, an element id not in ``state``, coordinates that are off screen or lack
    ``why_coordinates``, a non-http(s) ``navigate``, ``wait.ms`` above 10000, or any
    other malformed argument. ``None`` values count as "not given".
    """
    if not isinstance(name, str) or name not in ACTION_NAMES:
        raise InvalidAction(
            f"unknown action {name!r}; use one of: {', '.join(ACTION_NAMES)}. Nothing was done."
        )
    if not isinstance(args, Mapping):
        raise InvalidAction(f"{name}: arguments must be an object. Nothing was done.")
    given = {k: v for k, v in args.items() if v is not None}
    unknown = sorted(str(k) for k in given if k not in _ALLOWED_ARGS[name])
    if unknown:
        allowed = ", ".join(sorted(_ALLOWED_ARGS[name]))
        # Keys are model-authored: repr() escapes every line break, and each is capped.
        shown = ", ".join(repr(k[:60]) for k in unknown[:10])
        raise InvalidAction(
            f"{name}: unknown argument(s) {shown}; allowed: {allowed}. "
            "Nothing was done."
        )

    intent = _text(given, "intent", name)
    selector = given.pop("selector", None)
    if selector is not None:
        if any(k in given for k in ("element_id", "x", "y")):
            raise _fail(name, "give either a selector or a direct target")
        try:
            given["element_id"] = resolve_selector(selector, state).id
        except ValueError as exc:
            raise _fail(name, str(exc)) from exc
    checker = _CHECKERS[name]
    out, target = checker(name, given, state)
    if selector is not None:
        out["selector"] = copy.deepcopy(selector)
    destination = state.element(out["to_element_id"]) if "to_element_id" in out else None
    return PlannedAction(
        name=name,
        args=out,
        intent=intent,
        expect_role=target.role if target else "",
        expect_label=target.label if target else "",
        expect_to_role=destination.role if destination else "",
        expect_to_label=destination.label if destination else "",
    )


def _fail(name: str, message: str) -> InvalidAction:
    return InvalidAction(f"{name}: {message}. Nothing was done.")


def _text(args: Mapping[str, Any], key: str, name: str, *, allow_empty: bool = False) -> str:
    if key not in args:
        raise _fail(name, f"'{key}' is required")
    value = args[key]
    if not isinstance(value, str):
        raise _fail(name, f"'{key}' must be a string")
    if not allow_empty and not value.strip():
        raise _fail(name, f"'{key}' must not be empty")
    return value if allow_empty else value.strip()


def _integer(value: Any, what: str, name: str) -> int:
    # Gemini delivers JSON numbers as floats (7 arrives as 7.0): accept integral floats.
    if isinstance(value, bool) or not isinstance(value, int | float):
        raise _fail(name, f"{what} must be an integer")
    if isinstance(value, float):
        if not value.is_integer():
            raise _fail(name, f"{what} must be an integer")
        return int(value)
    return value


def _element(args: Mapping[str, Any], key: str, name: str, state: ScreenState) -> Element:
    element_id = _integer(args[key], f"'{key}'", name)
    found = state.element(element_id)
    if found is None:
        raise _fail(
            name,
            f"element #{element_id} is not in the current element list; "
            "use an id from the latest screen",
        )
    return found


def _point(
    args: Mapping[str, Any], kx: str, ky: str, name: str, state: ScreenState
) -> tuple[float, float]:
    if (kx in args) != (ky in args):
        raise _fail(name, f"'{kx}' and '{ky}' must be given together")
    coords = []
    for key in (kx, ky):
        value = args[key]
        if isinstance(value, bool) or not isinstance(value, int | float):
            raise _fail(name, f"'{key}' must be a number")
        if not math.isfinite(value):
            raise _fail(name, f"'{key}' must be a finite number")
        coords.append(float(value))
    x, y = coords
    if not (0 <= x < state.width_pt and 0 <= y < state.height_pt):
        raise _fail(
            name,
            f"point ({x:g}, {y:g}) is outside the screen "
            f"(0..{state.width_pt} x 0..{state.height_pt} points)",
        )
    _text(args, "why_coordinates", name)
    return x, y


def _target(
    name: str,
    args: Mapping[str, Any],
    out: dict[str, Any],
    state: ScreenState,
    *,
    required: bool,
) -> Element | None:
    """Element-or-point target. Writes ``element_id`` or ``x``/``y`` into ``out``."""
    has_element = "element_id" in args
    has_point = "x" in args or "y" in args
    if has_element and has_point:
        raise _fail(name, "give either element_id or x/y, not both")
    if has_element:
        element = _element(args, "element_id", name, state)
        out["element_id"] = element.id
        return element
    if has_point:
        out["x"], out["y"] = _point(args, "x", "y", name, state)
        return None
    if required:
        raise _fail(name, "a target is required: element_id (preferred) or x/y")
    return None


def _keep_why(name: str, args: Mapping[str, Any], out: dict[str, Any]) -> None:
    """Keep the (already checked) justification when a point target is used, for audit."""
    if any(k in out for k in ("x", "to_x")):
        out["why_coordinates"] = _text(args, "why_coordinates", name)


_Result = tuple[dict[str, Any], Element | None]


def _check_pointer(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    out: dict[str, Any] = {}
    target = _target(name, args, out, state, required=True)
    _keep_why(name, args, out)
    return out, target


#: Ruling 92: line and page separators typed as text (U+0085 is also C1; U+000B/U+000C are
#: also C0). Tab, newline and return are the only control characters type_text accepts.
_TYPE_TEXT_SEPARATORS = frozenset("\u0085\u2028\u2029\u000b\u000c")
_TYPE_TEXT_CONTROLS_ALLOWED = frozenset("\t\n\r")


def _untypeable(text: str) -> str | None:
    """The first character type_text refuses (any Cc but tab/newline/return, or a
    line/page separator), else ``None``."""
    for char in text:
        if char in _TYPE_TEXT_CONTROLS_ALLOWED:
            continue
        if char in _TYPE_TEXT_SEPARATORS or unicodedata.category(char) == "Cc":
            return char
    return None


def _check_type_text(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    out: dict[str, Any] = {}
    target = _target(name, args, out, state, required=False)
    _keep_why(name, args, out)
    mode = args.get("mode", "insert")
    if mode not in TYPE_MODES:
        raise _fail(name, f"'mode' must be one of {', '.join(TYPE_MODES)}")
    text = _text(args, "text", name, allow_empty=True)
    if mode == "insert" and not text:
        raise _fail(name, "'text' must not be empty when inserting")
    if len(text.encode("utf-16-le")) // 2 > MAX_TYPE_TEXT_UNITS:
        raise _fail(
            name,
            f"'text' is longer than {MAX_TYPE_TEXT_UNITS} UTF-16 code units; type it in parts",
        )
    bad = _untypeable(text)
    if bad is not None:
        # Name the code point only: the text itself may be private.
        raise _fail(
            name,
            f"'text' contains the control or separator character U+{ord(bad):04X}; only tab, "
            "newline and return may be typed",
        )
    out["text"] = text
    out["mode"] = mode
    return out, target


def _check_select_text(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    if "element_id" not in args:
        raise _fail(name, "'element_id' is required")
    target = _element(args, "element_id", name, state)
    out: dict[str, Any] = {"element_id": target.id}
    if ("match" in args) == ("range" in args):
        raise _fail(name, "give exactly one of 'match' or 'range'")
    if "match" in args:
        out["match"] = _text(args, "match", name, allow_empty=True)
        if not out["match"]:
            raise _fail(name, "'match' must not be empty")
    else:
        raw = args["range"]
        if not isinstance(raw, list | tuple) or len(raw) != 2:
            raise _fail(name, "'range' must be [location, length]")
        loc, length = (_integer(v, "'range'", name) for v in raw)
        if loc < 0 or length < 0:
            raise _fail(name, "'range' values must not be negative")
        out["range"] = [loc, length]
    return out, target


def _check_document(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    target = _element(args, "element_id", name, state)
    if target.secure or sensitive_label(target.label) or target.role not in {"AXTextArea", "AXTextField", "AXStaticText"}:
        raise _fail(name, "requires a readable, nonsecure native text control")
    out: dict[str, Any] = {"element_id": target.id}
    if name == "read_text":
        offset = _integer(args.get("offset", 0), "offset", name)
        length = _integer(args.get("length", 4000), "length", name)
        if not 0 <= offset <= 2_000_000 or not 1 <= length <= 8000:
            raise _fail(name, "offset or chunk size outside bounds")
        out.update(offset=offset, length=length)
    else:
        if target.role != "AXTextArea":
            raise _fail(name, "exact document editing requires an AXTextArea")
        revision = _text(args, "revision", name)
        match, text = _text(args, "match", name, allow_empty=True), _text(args, "text", name, allow_empty=True)
        if (not re.fullmatch(r"[a-f0-9]{64}", revision) or not match
                or any(len(v.encode("utf-16-le")) // 2 > 8000 for v in (match, text))):
            raise _fail(name, "invalid revision or replacement bounds")
        if any(unicodedata.category(c) == "Cc" and c not in "\n\r\t" for c in text):
            raise _fail(name, "replacement contains control characters")
        out.update(revision=revision, match=match, text=text)
    return out, target


def _check_key(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    """Canonical ``modifier+...+key`` (R39): known names only, one key last, no repeats."""
    combo = _text(args, "combo", name).lower()
    parts = [part.strip() for part in combo.split("+")]
    if any(not part or any(ch.isspace() for ch in part) for part in parts):
        raise _fail(name, "'combo' must be keys joined by '+', e.g. 'cmd+shift+4'")
    parts = [KEY_ALIASES.get(part, part) for part in parts]
    *modifiers, key = parts
    if key not in _KEY_NAME_SET:
        raise _fail(
            name,
            f"unknown key {key[:30]!r} (exactly one key, last); use a letter, digit or "
            "punctuation character, f1-f20, or one of: " + ", ".join(_NAMED_KEYS[:17]),
        )
    for modifier in modifiers:
        if modifier not in KEY_MODIFIERS:
            raise _fail(
                name,
                f"{modifier[:30]!r} is not a modifier ({', '.join(KEY_MODIFIERS)}); "
                "a combo is modifiers then exactly one key",
            )
    if len(set(modifiers)) != len(modifiers):
        raise _fail(name, "a modifier is repeated in 'combo'")
    # Ruling 66 (over R39's "order given"): the payload carries the canonical spelling,
    # modifiers sorted, so the session's denial signatures and the executor's input agree.
    return {"combo": canonical_combo("+".join([*modifiers, key]))}, None


def _check_scroll(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    out: dict[str, Any] = {}
    target = _target(name, args, out, state, required=True)
    _keep_why(name, args, out)
    direction = args.get("direction")
    if direction not in SCROLL_DIRECTIONS:
        raise _fail(name, f"'direction' must be one of {', '.join(SCROLL_DIRECTIONS)}")
    amount = _integer(args.get("amount", DEFAULT_SCROLL_AMOUNT), "'amount'", name)
    if not 1 <= amount <= MAX_SCROLL_AMOUNT:
        raise _fail(name, f"'amount' must be between 1 and {MAX_SCROLL_AMOUNT}")
    out["direction"] = direction
    out["amount"] = amount
    return out, target


def _check_drag(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    out: dict[str, Any] = {}
    target = _target(name, args, out, state, required=True)
    has_element = "to_element_id" in args
    has_point = "to_x" in args or "to_y" in args
    if has_element == has_point:
        raise _fail(name, "give exactly one destination: to_element_id or to_x/to_y")
    if has_element:
        out["to_element_id"] = _element(args, "to_element_id", name, state).id
    else:
        out["to_x"], out["to_y"] = _point(args, "to_x", "to_y", name, state)
    _keep_why(name, args, out)
    return out, target


#: Longest app name ``open_app`` / ``focus_window`` accept (Ruling 48).
MAX_APP_NAME_CHARS = 100
#: Names that run code when opened (fix round 2): never an app name.
_EXECUTABLE_APP_SUFFIXES = (
    ".command", ".sh", ".tool", ".pkg", ".mpkg", ".terminal", ".workflow", ".scpt",
    ".applescript",
)
#: "<display name>.app" is allowed only for a plain display name.
_PLAIN_APP_NAME = re.compile(r"[\w .&'()+,-]+")


def _app_name(args: Mapping[str, Any], key: str, name: str) -> str:
    """An app NAME (Ruling 48): no path separators, ``..``, leading dot or control
    characters, at most ``MAX_APP_NAME_CHARS``. The reason shows the name escaped."""
    value = _text(args, key, name)
    raw = str(args[key])  # check before stripping: trailing NEL / U+2028 count too
    if len(value) > MAX_APP_NAME_CHARS:
        raise _fail(name, f"'{key}' must be at most {MAX_APP_NAME_CHARS} characters")
    pathlike = "/" in value or "\\" in value or ".." in value or value.startswith(".")
    control = any(
        unicodedata.category(ch) in ("Cc", "Cf", "Zl", "Zp") or (ch.isspace() and ch != " ")
        for ch in raw.strip(" ")
    )
    if pathlike or control:
        raise _fail(
            name,
            f"'{key}' must be an application name, not a path or control text "
            f"(got {value[:60]!r})",
        )
    lowered = value.lower()
    if lowered.endswith(_EXECUTABLE_APP_SUFFIXES) or (
        lowered.endswith(".app") and not _PLAIN_APP_NAME.fullmatch(value[: -len(".app")])
    ):
        raise _fail(
            name,
            f"'{key}' must be an application's display name, not a script or installer "
            f"(got {value[:60]!r})",
        )
    return value


def _check_open_app(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    return {"name": _app_name(args, "name", name)}, None


def _check_focus_window(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    out: dict[str, Any] = {"name": _app_name(args, "name", name)}
    if "title" in args:
        title = _text(args, "title", name, allow_empty=True).strip()
        if title:
            out["title"] = title
    return out, None


def _check_navigate(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    if "url" not in args:
        raise _fail(name, "'url' is required")
    url = normalize_navigate_url(args["url"])
    if url is None:
        raise _fail(
            name,
            "only http:// or https:// URLs with a host name can be opened; other schemes "
            "(file:, javascript:, app or system-settings schemes, smb:, ...) are blocked",
        )
    try:
        port = urlsplit(url).port
    except ValueError:
        port = -1
    if port is not None and not 1 <= port <= 65535:
        raise _fail(name, "the URL's port must be a number from 1 to 65535")
    return {"url": url}, None


#: S7: the longest command line (the chat shell's ``schemas/shell.json`` limit).
MAX_SHELL_COMMAND_CHARS = 8000


def _check_run_shell(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    _text(args, "command", name)  # must not be blank
    command = args["command"]
    if len(command) > MAX_SHELL_COMMAND_CHARS:
        # S7: the chat shell's own limit (schemas/shell.json), as the same engine runs it.
        raise _fail(name, f"'command' is longer than {MAX_SHELL_COMMAND_CHARS} characters")
    # Rulings 68 and 77: only visible text, tab and newline, so the guard card's
    # full_what is exactly (and visibly) the string the app executes.
    if any(_hidden_in_command(ch) for ch in command):
        raise _fail(
            name,
            "'command' contains a control, format or invisible character (only visible "
            "text, tab and newline are allowed)",
        )
    return {"command": command}, None


#: Default_Ignorable_Code_Point, Unicode 15.0.0, from DerivedCoreProperties.txt
#: (https://www.unicode.org/Public/15.0.0/ucd/DerivedCoreProperties.txt). Python has no
#: API for this property, so the ranges are embedded (inclusive).
DEFAULT_IGNORABLE_RANGES: tuple[tuple[int, int], ...] = (
    (0x00AD, 0x00AD),
    (0x034F, 0x034F),
    (0x061C, 0x061C),
    (0x115F, 0x1160),
    (0x17B4, 0x17B5),
    (0x180B, 0x180F),
    (0x200B, 0x200F),
    (0x202A, 0x202E),
    (0x2060, 0x206F),
    (0x3164, 0x3164),
    (0xFE00, 0xFE0F),
    (0xFEFF, 0xFEFF),
    (0xFFA0, 0xFFA0),
    (0xFFF0, 0xFFF8),
    (0x1BCA0, 0x1BCA3),
    (0x1D173, 0x1D17A),
    (0xE0000, 0xE0FFF),
)


def _default_ignorable(code: int) -> bool:
    return any(low <= code <= high for low, high in DEFAULT_IGNORABLE_RANGES)


def _hidden_in_command(ch: str) -> bool:
    """Characters a shell command may not contain (Rulings 68, 77, 78).

    Letters and marks of any script stay allowed (non-English file names); only what is
    invisible, reorders text or has no assigned meaning is refused.
    """
    code = ord(ch)
    if ch in "\t\n":
        return False
    return (
        code < 0x20 or code == 0x7F            # C0 controls, DEL
        or 0x80 <= code <= 0x9F                # C1 controls
        or code in (0x2028, 0x2029)            # line / paragraph separators
        # U+034F, U+180B-180F, variation selectors, tags, Hangul fillers, ...
        or _default_ignorable(code)
        # format (bidi, zero-width), unassigned, private use, surrogate
        or unicodedata.category(ch) in ("Cf", "Cn", "Co", "Cs")
    )


#: Ruling 75b: a run_shell's rights must fit IN FULL on one approval card (one path per
#: line); the app refuses anything larger (``ShellRunRights.maxPaths`` and friends).
MAX_SHELL_WRITE_PATHS = 8
MAX_SHELL_PATH_BYTES = 512
MAX_SHELL_PATHS_TOTAL_BYTES = 2048


def shell_path_acceptable(path: str) -> bool:
    """Ruling 75b: an approvable outside-write path is absolute, at most 512 UTF-8 bytes,
    has none of the characters a command may not contain, no tab or newline either, and no
    path component that starts with a combining mark (the app checks the same)."""
    if not path.startswith("/") or len(path.encode("utf-8")) > MAX_SHELL_PATH_BYTES:
        return False
    if any(ch in "\t\n" or _hidden_in_command(ch) for ch in path):
        return False
    return not any(part and unicodedata.category(part[0]).startswith("M")
                   for part in path.split("/"))


def shell_rights_problem(paths: Sequence[str]) -> str | None:
    """Why these outside-write paths can't be put on a card (Ruling 75b), or ``None``."""
    if (len(paths) > MAX_SHELL_WRITE_PATHS
            or any(len(p.encode("utf-8")) > MAX_SHELL_PATH_BYTES for p in paths)
            or sum(len(p.encode("utf-8")) for p in paths) > MAX_SHELL_PATHS_TOTAL_BYTES):
        return (f"the command would write to too many or too long places outside the allowed "
                f"folders to show in full on the approval card (at most "
                f"{MAX_SHELL_WRITE_PATHS} paths, {MAX_SHELL_PATH_BYTES} bytes each, "
                f"{MAX_SHELL_PATHS_TOTAL_BYTES} in all). Split it into smaller steps.")
    if not all(shell_path_acceptable(p) for p in paths):
        return ("a path the command writes outside the allowed folders has a control, format, "
                "invisible or combining character, so it can't be approved. Use a plain path.")
    return None


#: Ruling 77f: a git init/clone argv shown in full on the card, one element per line.
MAX_SHELL_GIT_ARGV = 16


def shell_git_argv_problem(argv: Sequence[str]) -> str | None:
    """Why a ``git_argv`` can't be put on a card (Ruling 77f), or ``None``."""
    if len(argv) > MAX_SHELL_GIT_ARGV or any(
        len(a.encode("utf-8")) > MAX_SHELL_PATH_BYTES or not a
        or any(ch in "\t\n" or _hidden_in_command(ch) for ch in a) for a in argv
    ):
        return ("the git command is too long or has characters that can't be shown in full "
                "on the approval card. Use a plain `git init <dir>` / `git clone <url> <dir>`.")
    return None


def _check_wait(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    if "ms" not in args:
        raise _fail(name, "'ms' is required")
    ms = _integer(args["ms"], "'ms'", name)
    if not 0 <= ms <= MAX_WAIT_MS:
        raise _fail(name, f"'ms' must be between 0 and {MAX_WAIT_MS}")
    return {"ms": ms}, None


def _check_ask_user(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    return {"question": _text(args, "question", name)}, None


def _check_done(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    return {"summary": _text(args, "summary", name), "evidence": _text(args, "evidence", name)}, None


def _check_notebook(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    if name == "set_plan":
        steps = args.get("steps")
        if not isinstance(steps, list) or not 1 <= len(steps) <= 100 or any(
            not isinstance(s, str) or not s.strip() or len(s) > 1000 for s in steps
        ):
            raise _fail(name, "steps must be 1–100 nonempty strings, at most 1000 chars each")
        return {"steps": list(steps)}, None
    fields = {"remember": ("key", "text"), "recall": ("key",),
              "complete_step": ("step_id", "evidence")}[name]
    values = {key: _text(args, key, name) for key in fields}
    for key, value in values.items():
        if len(value) > (80 if key in {"key", "step_id"} else 4000):
            raise _fail(name, f"{key} is too long")
    return values, None


def _check_observe(name: str, args: Mapping[str, Any]) -> _Result:
    try:
        expected = validate_expectation(args.get("expect"))
    except ValueError as exc:
        raise _fail(name, str(exc)) from exc
    timeout = _integer(args.get("timeout_ms", 5000), "timeout_ms", name)
    if not 0 <= timeout <= 10000:
        raise _fail(name, "timeout must be between 0 and 10000 ms")
    return {"expect": expected, "timeout_ms": timeout}, None


def _check_sequence(name: str, args: Mapping[str, Any], state: ScreenState) -> _Result:
    try:
        steps = validate_plan(args.get("steps"))
    except ValueError as exc:
        raise _fail(name, str(exc)) from exc
    for step in steps:
        if step["action"] != "type_text":
            continue
        try:
            field = resolve_selector(step["args"]["selector"], state)
        except ValueError:
            continue  # not on this screen yet: each step is re-resolved and re-checked live
        if field.secure or "AXSecureTextField" in (field.role, field.subrole):
            raise _fail(name, "a secure field can never be typed into from a queued routine")
    return {"steps": steps}, None


_CHECKERS = {
    "observe": lambda n, a, s: _check_observe(n, a),
    "sequence": _check_sequence,
    "read_text": _check_document,
    "edit_text": _check_document,
    "click": _check_pointer,
    "double_click": _check_pointer,
    "right_click": _check_pointer,
    "type_text": _check_type_text,
    "select_text": _check_select_text,
    "key": _check_key,
    "scroll": _check_scroll,
    "drag": _check_drag,
    "open_app": _check_open_app,
    "focus_window": _check_focus_window,
    "navigate": _check_navigate,
    "run_shell": _check_run_shell,
    "wait": _check_wait,
    "ask_user": _check_ask_user,
    "done": _check_done,
    "set_plan": _check_notebook,
    "remember": _check_notebook,
    "recall": _check_notebook,
    "complete_step": _check_notebook,
}


# --- payload --------------------------------------------------------------------------


def to_payload(action: PlannedAction) -> dict:
    """The ``act`` ActionPayload for ``action`` (protocol C3 plus Ruling 6).

    Only the fields the action type sends are copied (never ``intent`` or
    ``why_coordinates``). An ``element_id`` target also carries ``expect_role`` and
    ``expect_label``, a ``to_element_id`` destination ``expect_to_role`` and
    ``expect_to_label`` (optional fields, Rulings 6, 10, 11). Raises ``ValueError`` for ``ask_user`` / ``done`` (handled in the
    backend, never sent) and for unknown names.
    """
    if action.name in BACKEND_ONLY_ACTIONS:
        raise ValueError(f"{action.name} is handled by the backend and is never sent to the app")
    fields = _PAYLOAD_FIELDS.get(action.name)
    if fields is None:
        raise ValueError(f"unknown action {action.name!r}")
    payload: dict[str, Any] = {"type": action.name}
    for key in fields:
        if key in action.args:
            value = action.args[key]
            payload[key] = list(value) if key == "range" else value
    if "element_id" in payload:
        payload["expect_role"] = action.expect_role
        payload["expect_label"] = action.expect_label
    if "to_element_id" in payload:
        payload["expect_to_role"] = action.expect_to_role
        payload["expect_to_label"] = action.expect_to_label
    return payload
