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

from agent_host.computer_use.actions import normalize_navigate_url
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


# ``navigate`` URL policy: ``normalize_navigate_url`` now lives in ``actions.py``.
NAVIGATE_REFUSED_ERROR = (
    "refused: navigate only opens http:// or https:// URLs with a host name; "
    "other URL schemes (file:, javascript:, app or system-settings schemes, "
    "smb:, ...) are blocked. The action was NOT executed."
)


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
