"""Simulated accessibility trees, and the app's walk that turns one into a wire payload.

A world (``worlds.py``) builds the FULL accessibility tree of its window as ``Node``s:
every row of a long list, every paragraph below the fold, containers that are never
listed. ``walk`` then does what the Mac app's ``AXElementMapBuilder`` does
(``ui/AIAgentUI/Services/ComputerUse/Live/AXElementMap.swift``), so the backend receives
exactly what it would receive from the real app:

* depth-first from the window, then the menu bar; ids in traversal order, from 1;
* a node whose frame does not meet the visible clip is pruned with its subtree (clip:
  the screen, narrowed by every ``AXScrollArea`` / ``AXWebArea`` / ``AXWindow`` frame);
* only "targets" are listed: target roles, anything with an action or secure, static text
  with a value, other non-container roles with a label;
* a secure field is listed without its value, and its subtree is never walked;
* ``AXScrollBar`` subtrees are skipped; depth is capped at 25;
* at most ``max_elements`` (400, the backend's request) are listed, then the walk stops and
  the payload says ``truncated``;
* a value is capped at 200 characters (``maxValueScalars``).

``to_wire`` renders the walk as a ``computer.screen_state`` payload; the backend parses it
with the real ``screen_state_from_payload``.
"""

from __future__ import annotations

import base64
import struct
import zlib
from collections.abc import Iterator
from dataclasses import dataclass, field
from functools import lru_cache
from typing import Any

#: The screen every scenario runs on: a 1440 x 900 pt display at 2x.
SCREEN_W, SCREEN_H, SCALE = 1440, 900, 2.0

TARGET_ROLES = frozenset(
    {
        "AXWindow",
        "AXWebArea",
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXMenuButton",
        "AXSlider",
        "AXLink",
        "AXMenuBarItem",
        "AXMenuItem",
        "AXDisclosureTriangle",
        "AXIncrementor",
        "AXColorWell",
        "AXDateField",
        "AXRow",
        "AXSegment",
    }
)
CONTAINER_ROLES = frozenset(
    {
        "AXGroup",
        "AXScrollArea",
        "AXSplitGroup",
        "AXSplitter",
        "AXLayoutArea",
        "AXLayoutItem",
        "AXUnknown",
        "AXToolbar",
        "AXList",
        "AXOutline",
        "AXTable",
        "AXColumn",
        "AXBrowser",
        "AXTabGroup",
        "AXGrowArea",
        "AXMatte",
        "AXRuler",
        "AXRulerMarker",
        "AXSheet",
        "AXDrawer",
        "AXMenuBar",
        "AXMenu",
        "AXApplication",
        "AXCell",
        "AXScrollBar",
        "AXValueIndicator",
    }
)
CLIPPING_ROLES = frozenset({"AXScrollArea", "AXWebArea", "AXWindow"})
PRUNED_ROLES = frozenset({"AXScrollBar"})
MAX_ELEMENTS = 400
MAX_DEPTH = 25
MAX_VALUE_CHARS = 200

_DEFAULT_ACTIONS: dict[str, tuple[str, ...]] = {
    "AXButton": ("AXPress",),
    "AXLink": ("AXPress", "AXShowMenu"),
    "AXCheckBox": ("AXPress",),
    "AXRadioButton": ("AXPress",),
    "AXPopUpButton": ("AXPress", "AXShowMenu"),
    "AXMenuButton": ("AXPress",),
    "AXMenuBarItem": ("AXPress", "AXCancel"),
    "AXMenuItem": ("AXPress", "AXCancel"),
    "AXDisclosureTriangle": ("AXPress",),
    "AXRow": ("AXShowMenu",),
    "AXTextField": ("AXConfirm", "AXShowMenu"),
    "AXSearchField": ("AXConfirm", "AXCancel"),
    "AXComboBox": ("AXConfirm",),
    "AXTextArea": ("AXShowMenu",),
    "AXSlider": ("AXIncrement", "AXDecrement"),
    "AXSegment": ("AXPress",),
}

Frame = tuple[float, float, float, float]


@dataclass
class Node:
    """One node of a simulated AX tree. ``key`` is the world's stable name for it."""

    key: str
    role: str
    label: str = ""
    value: str = ""
    frame: Frame = (0.0, 0.0, 0.0, 0.0)
    subrole: str = ""
    enabled: bool = True
    focused: bool = False
    selected: bool = False
    secure: bool = False
    text_selection: tuple[int, int] | None = None
    actions: tuple[str, ...] | None = None  # None: the role's usual actions
    children: list[Node] = field(default_factory=list)

    def add(self, key: str, role: str, label: str = "", **attrs: Any) -> Node:
        child = Node(key, role, label, **attrs)
        self.children.append(child)
        return child

    def iter(self) -> Iterator[Node]:
        yield self
        for child in self.children:
            yield from child.iter()

    @property
    def resolved_actions(self) -> tuple[str, ...]:
        if self.actions is not None:
            return self.actions
        return _DEFAULT_ACTIONS.get(self.role, ())


def count_nodes(root: Node) -> int:
    return sum(1 for _ in root.iter())


def _intersects(a: Frame, b: Frame) -> bool:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah


def _intersection(a: Frame, b: Frame) -> Frame:
    x1, y1 = max(a[0], b[0]), max(a[1], b[1])
    x2 = min(a[0] + a[2], b[0] + b[2])
    y2 = min(a[1] + a[3], b[1] + b[3])
    return (x1, y1, max(0.0, x2 - x1), max(0.0, y2 - y1))


def _is_target(node: Node) -> bool:
    if node.secure or node.role in TARGET_ROLES:
        return True
    if node.resolved_actions:
        return True
    if node.role in CONTAINER_ROLES:
        return False
    if node.role == "AXStaticText":
        return bool(node.value)
    return bool(node.label)


@dataclass(frozen=True)
class Listed:
    """One listed node, as the app's walk emitted it."""

    node: Node
    ancestry: tuple[str, ...]


@dataclass
class WalkResult:
    listed: list[Listed]
    truncated: bool
    visited: int  # nodes read (pruned subtrees are never read)


def walk(
    window: Node,
    menu_bar: Node | None = None,
    *,
    max_elements: int = MAX_ELEMENTS,
    max_depth: int = MAX_DEPTH,
) -> WalkResult:
    """What the app lists for ``window`` (then ``menu_bar``): see the module docstring."""
    out: list[Listed] = []
    state = {"truncated": False, "stopped": False, "visited": 0}
    screen: Frame = (0.0, 0.0, float(SCREEN_W), float(SCREEN_H))

    def emit(node: Node, clip: Frame, ancestry: tuple[str, ...]) -> None:
        x, y, w, h = node.frame
        if w <= 0 or h <= 0 or not _intersects(node.frame, clip) or not _is_target(node):
            return
        if len(out) >= max_elements:
            state["truncated"] = state["stopped"] = True
            return
        out.append(Listed(node, ancestry if len(ancestry) <= 64 else ()))

    def visit(node: Node, depth: int, clip: Frame, ancestry: tuple[str, ...]) -> None:
        if state["stopped"]:
            return
        x, y, w, h = node.frame
        if w > 0 and h > 0 and not _intersects(node.frame, clip):
            return  # pruned: scrolled away or off screen, with its whole subtree
        state["visited"] += 1
        emit(node, clip, ancestry)
        if state["stopped"] or node.secure or node.role in PRUNED_ROLES or not node.children:
            return
        if depth >= max_depth:
            state["truncated"] = True
            return
        child_clip = clip
        if node.role in CLIPPING_ROLES and w > 0 and h > 0:
            child_clip = _intersection(clip, node.frame)
        for child in node.children:
            visit(child, depth + 1, child_clip, (*ancestry, node.role))
            if state["stopped"]:
                return

    visit(window, 0, screen, ())
    if menu_bar is not None and not state["stopped"]:
        for item in menu_bar.children:
            if state["stopped"]:
                break
            state["visited"] += 1
            emit(item, screen, ())
    return WalkResult(out, bool(state["truncated"]), int(state["visited"]))


def element_dict(listed: Listed, element_id: int, *, leak_secure: bool = False) -> dict[str, Any]:
    """One wire ``Element``. ``leak_secure`` simulates a buggy app that sends a secure
    field's value anyway (the backend's parser must drop it)."""
    node = listed.node
    value = node.value[:MAX_VALUE_CHARS]
    if node.secure and not leak_secure:
        value = ""
    selection = None if node.secure else node.text_selection
    return {
        "id": element_id,
        "role": node.role,
        "subrole": node.subrole,
        "label": node.label,
        "value": value,
        "frame": [float(c) for c in node.frame],
        "enabled": node.enabled,
        "focused": node.focused,
        "selected": node.selected,
        "secure": node.secure,
        "text_selection": list(selection) if selection is not None else None,
        "actions": list(node.resolved_actions),
        "ancestry": list(listed.ancestry),
    }


def to_wire(
    result: WalkResult,
    *,
    perceive_id: int,
    app_name: str,
    bundle_id: str,
    window_title: str,
    url: str,
    screenshot_b64: str,
    screenshot_mime: str,
    fullscreen: bool | None = False,
    leak_secure: bool = False,
) -> tuple[dict[str, Any], list[str]]:
    """The ``computer.screen_state`` payload, and the node key behind each id (index id-1)."""
    elements = [
        element_dict(listed, i, leak_secure=leak_secure)
        for i, listed in enumerate(result.listed, start=1)
    ]
    payload: dict[str, Any] = {
        "screenshot_png_b64": screenshot_b64,
        "width_pt": SCREEN_W,
        "height_pt": SCREEN_H,
        "scale": SCALE,
        "app_name": app_name,
        "bundle_id": bundle_id,
        "window_title": window_title,
        "url": url,
        "elements": elements,
        "truncated": result.truncated,
        "tier": "ax" if len(elements) > 1 or result.truncated else "canvas",
        "perceive_id": perceive_id,
        "window_fullscreen": fullscreen,
    }
    if screenshot_b64:
        payload["screenshot_mime"] = screenshot_mime
    return payload, [listed.node.key for listed in result.listed]


# --- screenshots ----------------------------------------------------------------------------


def _png_chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


@lru_cache(maxsize=64)
def fake_image(mime: str, width: int, height: int, size: int) -> str:
    """Base64 of an image of ``width`` x ``height`` pixels that is ``size`` bytes long.

    Real headers (PNG IHDR with its CRC; JPEG SOI, JFIF APP0 and a baseline SOF0), so the
    reasoner's ``image_size`` reads the true pixel size; the body is filler of the modelled
    encoded size (nothing decodes the pixels). Cached: the same screen costs no re-encode.
    """
    if mime == "image/png":
        head = b"\x89PNG\r\n\x1a\n" + _png_chunk(
            b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
        )
        tail = _png_chunk(b"IEND", b"")
        body_len = max(0, size - len(head) - len(tail) - 12)
        body = _png_chunk(b"IDAT", bytes(body_len))
        data = head + body + tail
    elif mime == "image/jpeg":
        app0 = b"\xff\xe0" + struct.pack(">H", 16) + b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
        sof0 = b"\xff\xc0" + struct.pack(">HBHHB", 17, 8, height, width, 3) + bytes(9)
        head = b"\xff\xd8" + app0 + sof0
        data = head + bytes(max(0, size - len(head) - 2)) + b"\xff\xd9"
    else:
        raise ValueError(mime)
    return base64.b64encode(data).decode("ascii")
