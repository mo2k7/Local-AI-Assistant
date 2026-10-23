# agent_host/computer_use/screen_state.py
"""Screen State: what the Mac app perceived, as the backend and the model see it.

This is the Python half of the ``computer.screen_state`` wire contract documented in
``docs/computer-use-live-protocol.md`` (the Swift half is ``LiveElement`` /
``ScreenStateProvider``). Both sides are tested against the shared fixtures in
``tests/fixtures/computer_use/``.

Ring rule: standard library only. Nothing here may import another ``agent_host`` module.

The app is an untrusted source of text (labels and values come from whatever app is on
screen), and the model is an untrusted principal, so this module is deliberately
defensive in two directions:

* ``parse_screen_state`` / ``parse_element`` validate the wire payload strictly and raise
  ``ValueError`` (never ``KeyError`` / ``TypeError``) on anything malformed, and they never
  keep the value of a secure (password) field, even if the sender included one.
* ``to_model_text`` renders every string JSON-quoted on a single line, so element text can
  neither fake extra element lines nor break the one-line-per-element format.
"""

import hashlib
import json
import math
import re
from collections.abc import Collection, Mapping
from dataclasses import dataclass, field
from typing import Any

#: What a secure field's value is replaced with in text shown to the model.
SECURE_MASK = "••••"
#: Last line of ``to_model_text`` when the app capped the list but every element it sent is
#: shown. When ``to_model_text`` itself cuts the list, ``_cut_marker`` says how many and why.
TRUNCATION_MARKER = "(element list truncated)"
#: Shown instead of an empty string when there are no elements (e.g. canvas apps).
NO_ELEMENTS_LINE = "(no accessible elements)"

TIERS = ("ax", "canvas")
#: The image formats the app may send in ``screenshot_png_b64`` (the key name predates
#: JPEG; it holds the image's base64 whatever the format). Missing means PNG.
IMAGE_MIMES = ("image/png", "image/jpeg")

#: How many elements ``to_model_text`` lists by default (the model's text only: the guard and
#: the pre-check always resolve targets against the full ``ScreenState.elements``).
MODEL_TEXT_LIMIT = 200
#: Roles that count as actionable (or as text entry) even when the app reports no AX actions.
ACTIONABLE_ROLES = frozenset(
    {
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton",
        "AXPopUpButton", "AXMenuItem", "AXComboBox", "AXSearchField", "AXSlider", "AXTab",
    }
)

_SECURE_ROLE = "AXSecureTextField"
_MAX_RENDERED_CHARS = 200
# Characters ``str.splitlines`` treats as line breaks that ``json.dumps`` leaves raw.
_LINE_BREAKS = {"\x85": "\\u0085", "\u2028": "\\u2028", "\u2029": "\\u2029"}


@dataclass(frozen=True)
class Element:
    """One accessibility element. ``frame`` is (x, y, w, h) in screen points, top-left origin."""

    id: int
    role: str
    subrole: str
    label: str
    value: str
    frame: tuple[float, float, float, float]
    enabled: bool
    focused: bool
    selected: bool
    secure: bool
    text_selection: tuple[int, int] | None
    actions: tuple[str, ...]
    # Native AX traversal path, root first. Missing on older clients: no provenance.
    # Never supplied by the model, and never inferred from on-screen words or geometry.
    ancestry: tuple[str, ...] = ()


@dataclass(frozen=True)
class ScreenState:
    """A perception result: annotated-screenshot payload plus the element map."""

    # repr=False: a base64 screenshot is megabytes and must not land in logs/test output.
    screenshot_png_b64: str = field(repr=False)
    width_pt: int
    height_pt: int
    scale: float
    app_name: str
    bundle_id: str
    window_title: str
    url: str
    elements: tuple[Element, ...]
    truncated: bool
    tier: str
    #: The app's number for this perceive (Ruling 86); -1 when the payload had none.
    perceive_id: int = -1
    # Native AXFullScreen on the perceived window. Missing/unsupported is unknown,
    # never inferred from page text, menu labels or a display-sized frame.
    window_fullscreen: bool | None = None
    #: True when the backend asked for this perceive with ``want_image=False`` (a pre-check
    #: or observe screen read as text only). Set by the backend's ``ScreenSource`` adapter,
    #: never parsed from the wire, so the app cannot claim it. An image the app withheld
    #: (redaction could not finish) leaves it False: that is a privacy outcome, not a choice.
    image_omitted: bool = False
    #: The format of ``screenshot_png_b64``: one of ``IMAGE_MIMES`` (A3). A client that
    #: predates the field sent PNG, so missing on the wire means ``"image/png"``.
    screenshot_mime: str = "image/png"
    #: True when the app sent a screenshot the backend could not parse (bad base64, bytes
    #: that are not the declared format, or no readable size): it was dropped for this
    #: turn (``screenshot_png_b64`` is then ``""``) so the model plans without it. Set by
    #: the backend (``reasoner.drop_unreadable_image``), never parsed from the wire.
    image_unreadable: bool = False

    def element(self, id: int) -> Element | None:
        """The element with this id, or ``None``."""
        for el in self.elements:
            if el.id == id:
                return el
        return None

    def fingerprint(self, *, include_ids: bool = True) -> str:
        """Hash of what is visible, for change detection (progress / post-checks).

        Covers app, window title, url and each element's (id, role, label, value, frame).
        The screenshot is excluded (it changes with the cursor, clock, animations), and so
        are focus/selection flags. Order of ``elements`` does not matter. Recovery can
        omit per-perception IDs to recognise the same cycle after renumbering.
        """
        rows = sorted(
            (el.id if include_ids else 0, el.role, el.label, el.value,
             tuple(float(c) for c in el.frame))
            for el in self.elements
        )
        canonical = json.dumps(
            [
                self.app_name,
                self.window_title,
                self.url,
                self.window_fullscreen,
                [
                    [r_id, role, label, value, list(frame)]
                    for r_id, role, label, value, frame in rows
                ],
            ],
            ensure_ascii=False,
            separators=(",", ":"),
        )
        return hashlib.sha256(canonical.encode("utf-8")).hexdigest()

    def to_model_text(
        self,
        limit: int = MODEL_TEXT_LIMIT,
        *,
        prioritize: bool = True,
        keep_ids: Collection[int] = (),
    ) -> str:
        """The element list as the model reads it: one line per element.

        ``#id role "label" = "value" [flags]`` — the ``= "value"`` part is omitted when the
        value is empty, a secure field's value is always shown as ``"••••"``, and flags
        (``focused``, ``selected``, ``disabled``, ``secure``, ``sel=loc,len``) are omitted
        when none apply. At most ``limit`` elements are listed.

        If this method cuts the list (``limit``) the last line is
        ``(element list truncated: N of M shown - scroll, use a selector, or x/y for anything
        not listed)``. If only the app capped the list, it is the bare
        ``(element list truncated)``.

        With ``prioritize`` (the default) a cut keeps the elements most likely to matter (see
        ``_select``): first ``keep_ids``, then the focused ones, then the actionable ones that
        are on the screen, then on-screen text, then the rest in tree order. Without it the
        first ``limit`` elements in tree order are kept. ``keep_ids`` (for example the element
        the owner pointed at) are kept first in either mode. Either way the elements that are
        listed stay in tree order and keep their ids, so the numbers on the screenshot marks
        still match. Only this text is shortened: the guard, the pre-check and selector
        resolution use ``self.elements``.
        """
        shown = _select(self, max(limit, 0), prioritize, frozenset(keep_ids))
        lines = [_element_line(el) for el in shown]
        if not lines:
            lines.append(NO_ELEMENTS_LINE)
        if len(shown) < len(self.elements):
            lines.append(_cut_marker(len(shown), len(self.elements)))
        elif self.truncated:
            lines.append(TRUNCATION_MARKER)
        return "\n".join(lines)


# --- rendering ------------------------------------------------------------------------


def _is_actionable(el: Element) -> bool:
    """Something the model might act on: any AX action, or an interactive/text-entry role."""
    return bool(el.actions) or el.role in ACTIONABLE_ROLES


def _on_screen(el: Element, width: float, height: float) -> bool:
    """Whether ``el`` has a non-empty frame overlapping the screen rectangle ``0..w, 0..h``."""
    x, y, w, h = el.frame
    return w > 0 and h > 0 and x < width and y < height and x + w > 0 and y + h > 0


def _cut_marker(shown: int, total: int) -> str:
    """The last line when ``to_model_text`` listed ``shown`` of ``total`` elements."""
    return (
        f"(element list truncated: {shown} of {total} shown \u2014 scroll, use a selector, "
        "or x/y for anything not listed)"
    )


def _select(
    state: ScreenState, limit: int, prioritize: bool, keep_ids: frozenset[int]
) -> tuple[Element, ...]:
    """At most ``limit`` elements, chosen by priority and returned in tree order.

    Nothing is dropped while the list fits. Otherwise, highest priority first (ties broken
    by tree order within each class):

    0. elements whose id is in ``keep_ids`` (always, in either mode);
    1. focused elements;
    2. actionable elements (a non-empty ``actions`` tuple, or one of ``ACTIONABLE_ROLES``,
       which include the text-entry roles) inside the window frame, meaning the frame is
       non-empty and overlaps the screen rectangle ``0..width_pt`` x ``0..height_pt``
       (the payload carries no separate window frame; elements scrolled out of view, in
       an off-screen list row, say, fall outside it);
    3. other elements inside the window frame that have a label or a value (static text
       content and the like), so they outrank empty containers and off-screen elements;
    4. everything else.

    If no element at all overlaps the screen (a window on another display), the frame test
    is skipped rather than demoting every element. Without ``prioritize`` the only
    distinction is class 0 versus the rest, i.e. tree order.
    """
    elements = state.elements
    if len(elements) <= limit:
        return elements
    width, height = float(state.width_pt), float(state.height_pt)
    on_screen = [_on_screen(el, width, height) for el in elements] if prioritize else []
    frame_known = any(on_screen)

    def rank(i: int) -> int:
        el = elements[i]
        if el.id in keep_ids:
            return 0
        if not prioritize:
            return 1
        if el.focused:
            return 1
        inside = on_screen[i] or not frame_known
        if inside and _is_actionable(el):
            return 2
        if inside and (el.label or el.value):
            return 3
        return 4

    keep = sorted(sorted(range(len(elements)), key=rank)[:limit])
    return tuple(elements[i] for i in keep)


def _quote(text: str) -> str:
    """JSON-quote ``text`` onto one physical line (also neutralises Unicode line breaks)."""
    if len(text) > _MAX_RENDERED_CHARS:
        text = text[:_MAX_RENDERED_CHARS] + "…"
    quoted = json.dumps(text, ensure_ascii=False)
    for raw, escaped in _LINE_BREAKS.items():
        quoted = quoted.replace(raw, escaped)
    return quoted


def _token(text: str) -> str:
    """A role rendered as a bare token: whitespace/control characters become underscores."""
    cleaned = "".join(ch if ch.isprintable() and not ch.isspace() else "_" for ch in text)
    return cleaned[:60] or "?"


def _element_line(el: Element) -> str:
    parts = [f"#{el.id}", _token(el.role), _quote(el.label)]
    if el.secure:
        parts.append(f"= {_quote(SECURE_MASK)}")
    elif el.value:
        parts.append(f"= {_quote(el.value)}")

    flags: list[str] = []
    if el.focused:
        flags.append("focused")
    if el.selected:
        flags.append("selected")
    if not el.enabled:
        flags.append("disabled")
    if el.secure:
        flags.append("secure")
    elif el.text_selection is not None:
        flags.append(f"sel={el.text_selection[0]},{el.text_selection[1]}")
    if flags:
        parts.append(f"[{' '.join(flags)}]")
    if el.ancestry:
        parts.append("ancestors=" + json.dumps(list(el.ancestry), ensure_ascii=True))
    return " ".join(parts)


# --- parsing --------------------------------------------------------------------------


def parse_screen_state(payload: Mapping[str, Any]) -> ScreenState:
    """Validate a ``computer.screen_state`` payload and build a ``ScreenState``.

    Raises ``ValueError`` if ``payload`` is not a mapping, has a non-empty ``error`` (the
    app could not perceive; the message carries the app's text), is missing a key, has a
    wrongly-typed value, has an unknown ``tier`` or has duplicate element ids. Unknown
    extra keys are ignored. The value of every secure element is discarded.
    """
    if not isinstance(payload, Mapping):
        raise ValueError(f"screen_state: payload must be an object, got {type(payload).__name__}")

    error = payload.get("error")
    if error not in (None, ""):
        if isinstance(error, str):
            raise ValueError(f"screen_state: perception failed: {error}")
        raise ValueError("screen_state: 'error' must be a string")

    tier = _get_str(payload, "tier", "screen_state")
    if tier not in TIERS:
        raise ValueError(f"screen_state: 'tier' must be one of {TIERS}, got {tier!r}")

    raw_elements = _get(payload, "elements", "screen_state")
    if not isinstance(raw_elements, list | tuple):
        raise ValueError("screen_state: 'elements' must be a list")
    elements = tuple(
        parse_element(raw, where=f"elements[{i}]") for i, raw in enumerate(raw_elements)
    )
    seen: set[int] = set()
    for el in elements:
        if el.id in seen:
            raise ValueError(f"screen_state: duplicate element id {el.id}")
        seen.add(el.id)

    scale = _get_number(payload, "scale", "screen_state")
    if scale <= 0:
        raise ValueError("screen_state: 'scale' must be positive")
    fullscreen = payload.get("window_fullscreen")
    if fullscreen is not None and type(fullscreen) is not bool:
        raise ValueError("screen_state: 'window_fullscreen' must be a boolean or null")

    return ScreenState(
        screenshot_png_b64=_get_str(payload, "screenshot_png_b64", "screen_state"),
        screenshot_mime=_get_screenshot_mime(payload),
        width_pt=_get_int(payload, "width_pt", "screen_state"),
        height_pt=_get_int(payload, "height_pt", "screen_state"),
        scale=scale,
        app_name=_get_str(payload, "app_name", "screen_state"),
        bundle_id=_get_str(payload, "bundle_id", "screen_state"),
        window_title=_get_str(payload, "window_title", "screen_state"),
        url=_get_str(payload, "url", "screen_state"),
        elements=elements,
        truncated=_get_bool(payload, "truncated", "screen_state"),
        tier=tier,
        perceive_id=_get_perceive_id(payload),
        window_fullscreen=fullscreen,
    )


def _get_screenshot_mime(payload: Mapping[str, Any]) -> str:
    """``screenshot_mime`` (A3): absent ⇒ ``"image/png"``; present ⇒ exactly one of the two
    known types (no case folding, no aliases, no null)."""
    if "screenshot_mime" not in payload:
        return "image/png"
    value = payload["screenshot_mime"]
    if not isinstance(value, str) or value not in IMAGE_MIMES:
        raise ValueError(f"screen_state: 'screenshot_mime' must be one of {IMAGE_MIMES}")
    return value


def _get_perceive_id(payload: Mapping[str, Any]) -> int:
    """``perceive_id`` (Ruling 86): absent ⇒ -1; present ⇒ a non-negative integer."""
    if "perceive_id" not in payload:
        return -1
    value = payload["perceive_id"]
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise ValueError("screen_state: 'perceive_id' must be a non-negative integer")
    return value


def parse_element(payload: Mapping[str, Any], *, where: str = "element") -> Element:
    """Validate one wire ``Element`` (also used for ``act_result.after``).

    Same rules as ``parse_screen_state``. The value is dropped when the element is secure,
    which includes any element whose role or subrole is ``AXSecureTextField`` even if the
    sender forgot to set ``secure``.
    """
    if not isinstance(payload, Mapping):
        raise ValueError(f"{where}: must be an object, got {type(payload).__name__}")

    role = _get_str(payload, "role", where)
    subrole = _get_str(payload, "subrole", where)
    secure = _get_bool(payload, "secure", where) or _SECURE_ROLE in (role, subrole)
    value = _get_str(payload, "value", where)

    return Element(
        id=_get_int(payload, "id", where),
        role=role,
        subrole=subrole,
        label=_get_str(payload, "label", where),
        value="" if secure else value,
        frame=_parse_frame(_get(payload, "frame", where), f"{where}.frame"),
        enabled=_get_bool(payload, "enabled", where),
        focused=_get_bool(payload, "focused", where),
        selected=_get_bool(payload, "selected", where),
        secure=secure,
        text_selection=_parse_selection(_get(payload, "text_selection", where), where),
        actions=_parse_actions(_get(payload, "actions", where), where),
        ancestry=_parse_ancestry(payload.get("ancestry", []), where),
    )


def _parse_ancestry(value: Any, where: str) -> tuple[str, ...]:
    if not isinstance(value, list) or len(value) > 64 or any(
        not isinstance(role, str) or not re.fullmatch(r"AX[A-Za-z0-9]{1,60}", role)
        for role in value
    ):
        raise ValueError(f"{where}: 'ancestry' must be a bounded list of AX roles")
    return tuple(value)


def _get(payload: Mapping[str, Any], key: str, where: str) -> Any:
    if key not in payload:
        raise ValueError(f"{where}: missing key {key!r}")
    return payload[key]


def _get_str(payload: Mapping[str, Any], key: str, where: str) -> str:
    value = _get(payload, key, where)
    if not isinstance(value, str):
        raise ValueError(f"{where}: {key!r} must be a string, got {type(value).__name__}")
    return value


def _get_bool(payload: Mapping[str, Any], key: str, where: str) -> bool:
    value = _get(payload, key, where)
    if not isinstance(value, bool):
        raise ValueError(f"{where}: {key!r} must be a boolean, got {type(value).__name__}")
    return value


def _get_int(payload: Mapping[str, Any], key: str, where: str) -> int:
    value = _get(payload, key, where)
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{where}: {key!r} must be an integer, got {type(value).__name__}")
    return value


def _get_number(payload: Mapping[str, Any], key: str, where: str) -> float:
    return _as_number(_get(payload, key, where), f"{where}: {key!r}")


def _as_number(value: Any, what: str) -> float:
    if isinstance(value, bool) or not isinstance(value, int | float):
        raise ValueError(f"{what} must be a number, got {type(value).__name__}")
    if not math.isfinite(value):
        raise ValueError(f"{what} must be finite")
    return float(value)


def _parse_frame(value: Any, what: str) -> tuple[float, float, float, float]:
    if not isinstance(value, list | tuple) or len(value) != 4:
        raise ValueError(f"{what} must be a list of 4 numbers [x, y, w, h]")
    x, y, w, h = (_as_number(v, what) for v in value)
    if w < 0 or h < 0:
        raise ValueError(f"{what} must not have a negative width or height")
    return (x, y, w, h)


def _parse_selection(value: Any, where: str) -> tuple[int, int] | None:
    if value is None:
        return None
    if (
        not isinstance(value, list | tuple)
        or len(value) != 2
        or any(isinstance(v, bool) or not isinstance(v, int) or v < 0 for v in value)
    ):
        raise ValueError(f"{where}: 'text_selection' must be null or [location, length] integers")
    return (value[0], value[1])


def _parse_actions(value: Any, where: str) -> tuple[str, ...]:
    if not isinstance(value, list | tuple) or not all(isinstance(a, str) for a in value):
        raise ValueError(f"{where}: 'actions' must be a list of strings")
    return tuple(value)


#: Rulings 95/97: roles that hold a whole page, pane or collection. The ONE list: the
#: guard and the session both import it.
CONTAINER_ROLES = frozenset(
    {
        "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXSheet", "AXBrowser",
        "AXTable", "AXOutline", "AXList", "AXApplication", "AXTabGroup", "AXGroup",
        "AXLayoutArea",
    }
)
#: ... or any element covering at least this share of the window.
CONTAINER_WINDOW_SHARE = 0.25


def _window_area(state: ScreenState) -> float:
    """The window for the 25% rule, failing closed: the largest AXWindow, else the
    bounding box of every element. Never the screen size (a big element in a smaller
    window would slip under 25%). The payload carries no separate front-window frame."""
    windows = [w for w in state.elements if w.role == "AXWindow"]
    if windows:
        return max(w.frame[2] * w.frame[3] for w in windows)
    if not state.elements:
        return 0.0
    left = min(e.frame[0] for e in state.elements)
    top = min(e.frame[1] for e in state.elements)
    right = max(e.frame[0] + e.frame[2] for e in state.elements)
    bottom = max(e.frame[1] + e.frame[3] for e in state.elements)
    return max(right - left, 0.0) * max(bottom - top, 0.0)


def is_container(el: Element, state: ScreenState) -> bool:
    """Whether ``el`` is a container (Rulings 95/97): a container role, or any element
    covering at least 25% of the window (see ``_window_area``).

    The one definition used by the session (point-keyed denials) and the guard (no
    "Allow for this task" on a container).
    """
    if el.role in CONTAINER_ROLES:
        return True
    window_area = _window_area(state)
    return window_area > 0 and el.frame[2] * el.frame[3] >= CONTAINER_WINDOW_SHARE * window_area
