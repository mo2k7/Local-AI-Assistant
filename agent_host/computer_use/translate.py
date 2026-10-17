# agent_host/computer_use/translate.py
"""Translate the computer-use model's function calls into Swift-executable
actions.

Function names, argument keys, and the 0-999 coordinate range are the REAL
vocabulary emitted by ``gemini-2.5-computer-use-preview-10-2025``, reconciled
against the live model (probe, 2026-07). The target vocabulary is
``ComputerAction`` on the Swift side (ui/.../ComputerUse/ComputerAction.swift):
click / move / type_text / key / scroll / drag / open_app / run_shell / wait /
navigate.
"""

from __future__ import annotations

import re
from urllib.parse import urlsplit

from agent_host.computer_use.coordinates import denormalize

# Pixels per scroll when the model gives only a direction. Perceptible but not
# wild; the loop re-plans from the next screenshot regardless.
_SCROLL_STEP_PX = 600


def _keys_list(raw) -> list[str]:
    """Normalize key_combination keys: the model emits either a '+'-joined
    string ("control+t") or a list (["cmd","t"])."""
    if isinstance(raw, str):
        return [k.strip() for k in raw.replace("-", "+").split("+") if k.strip()]
    if isinstance(raw, (list, tuple)):
        return [str(k).strip() for k in raw if str(k).strip()]
    return []


# ``navigate`` is handed to NSWorkspace.open on the Mac, which happily opens
# ANY registered URL scheme (file:, x-apple.systempreferences:, smb:, zoommtg:,
# javascript: in some browsers, ...). The model is untrusted, so only plain
# web URLs are allowed. The Swift executor enforces the same rule.
_ALLOWED_NAVIGATE_SCHEMES = frozenset({"http", "https"})
_URL_SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.\-]*:")

NAVIGATE_REFUSED_ERROR = (
    "refused: navigate only opens http:// or https:// URLs with a host name; "
    "other URL schemes (file:, javascript:, app or system-settings schemes, "
    "smb:, ...) are blocked. The action was NOT executed."
)


def normalize_navigate_url(raw: object) -> str | None:
    """Return a safe ``http(s)://host...`` URL, or None to refuse.

    A bare host ("example.com/path") gets ``https://``. Anything that already
    names a scheme must be http/https; an empty host is refused. Fail closed:
    ambiguous inputs like ``localhost:8080`` parse as a scheme and are refused.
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


def refusal_reason(name: str, args: dict | None) -> str:
    """Model-facing reason a call was not translated (and so not executed)."""
    if name == "navigate":
        return NAVIGATE_REFUSED_ERROR
    if name == "run_shell":
        return "refused: run_shell requires a non-empty command. The action was NOT executed."
    return f"unsupported action '{name}'. The action was NOT executed."


def _scroll_delta(direction: str, magnitude: int) -> tuple[int, int]:
    """direction + magnitude → (dx, dy) in Swift's wheel convention where
    positive dy scrolls content up, so 'down' yields negative dy."""
    m = magnitude if magnitude > 0 else _SCROLL_STEP_PX
    d = (direction or "down").lower()
    if d == "up":
        return (0, m)
    if d == "down":
        return (0, -m)
    if d == "left":
        return (m, 0)
    if d == "right":
        return (-m, 0)
    return (0, -m)


def translate_call(name: str, args: dict, width_pt: int, height_pt: int) -> dict | None:
    """Map one model call to a Swift action dict, or None if unsupported or
    refused (see ``refusal_reason``).

    ``width_pt``/``height_pt`` are the display point dimensions of the
    screenshot the model reasoned over; coordinates are denormalized against
    them.
    """
    a = args or {}

    def pt(kx: str = "x", ky: str = "y") -> tuple[int, int]:
        return denormalize(int(a.get(kx, 0)), int(a.get(ky, 0)), width_pt, height_pt)

    if name == "click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y,
                "button": a.get("button", "left"), "count": int(a.get("count", 1))}
    if name == "double_click_at":
        x, y = pt()
        return {"type": "click", "x": x, "y": y, "button": "left", "count": 2}
    if name == "hover_at":
        x, y = pt()
        return {"type": "move", "x": x, "y": y}
    if name == "type_text_at":
        x, y = pt()
        return {"type": "type_text", "x": x, "y": y, "text": a.get("text", ""),
                "press_enter": bool(a.get("press_enter", False))}
    if name == "scroll_at":
        x, y = pt()
        dx, dy = _scroll_delta(a.get("direction", "down"),
                               int(a.get("magnitude_in_pixels", 0)))
        return {"type": "scroll", "x": x, "y": y, "dx": dx, "dy": dy}
    if name == "scroll_document":
        dx, dy = _scroll_delta(a.get("direction", "down"),
                               int(a.get("magnitude_in_pixels", 0)))
        return {"type": "scroll", "x": width_pt // 2, "y": height_pt // 2, "dx": dx, "dy": dy}
    if name == "drag_and_drop":
        fx, fy = denormalize(int(a.get("x", 0)), int(a.get("y", 0)), width_pt, height_pt)
        tx, ty = denormalize(int(a.get("destination_x", 0)), int(a.get("destination_y", 0)),
                             width_pt, height_pt)
        return {"type": "drag", "from_x": fx, "from_y": fy, "to_x": tx, "to_y": ty}
    if name == "key_combination":
        return {"type": "key", "keys": _keys_list(a.get("keys"))}
    if name == "navigate":
        url = normalize_navigate_url(a.get("url", ""))
        if url is None:
            return None  # refused scheme / no host — see refusal_reason()
        return {"type": "navigate", "url": url}
    if name == "go_back":
        return {"type": "key", "keys": ["cmd", "["]}
    if name == "go_forward":
        return {"type": "key", "keys": ["cmd", "]"]}
    if name == "open_web_browser":
        return {"type": "open_app", "name": "Safari"}
    if name == "wait_5_seconds":
        return {"type": "wait", "ms": 5000}
    # Custom (non-predefined) functions we declare ourselves.
    if name == "open_app":
        return {"type": "open_app", "name": a.get("name", "")}
    if name == "run_shell":
        command = a.get("command", "")
        if not isinstance(command, str) or not command.strip():
            return None
        return {"type": "run_shell", "command": command}
    if name == "keyboard_shortcut":
        return {"type": "key", "keys": _keys_list(a.get("keys"))}
    return None
