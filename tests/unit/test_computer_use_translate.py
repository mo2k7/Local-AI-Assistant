# tests/unit/test_computer_use_translate.py
"""translate.py maps the REAL gemini-2.5-computer-use function vocabulary
(names, arg keys, 0-999 coords) onto the Swift ComputerAction vocabulary."""
from agent_host.computer_use.translate import translate_call


def test_click_at_is_denormalized():
    assert translate_call("click_at", {"x": 500, "y": 250}, 1440, 900) == \
        {"type": "click", "x": 720, "y": 225, "button": "left", "count": 1}


def test_type_text_at_carries_enter():
    assert translate_call("type_text_at", {"x": 0, "y": 0, "text": "hi", "press_enter": True}, 1000, 1000) == \
        {"type": "type_text", "x": 0, "y": 0, "text": "hi", "press_enter": True}


def test_hover_maps_to_move():
    assert translate_call("hover_at", {"x": 100, "y": 200}, 1000, 1000) == \
        {"type": "move", "x": 100, "y": 200}


def test_navigate_passes_url_through():
    assert translate_call("navigate", {"url": "https://en.wikipedia.org"}, 1000, 1000) == \
        {"type": "navigate", "url": "https://en.wikipedia.org"}


def test_key_combination_string_is_split():
    # The model emits keys as a '+'-joined string, Swift wants a list.
    assert translate_call("key_combination", {"keys": "control+t"}, 1000, 1000) == \
        {"type": "key", "keys": ["control", "t"]}


def test_key_combination_list_is_preserved():
    assert translate_call("key_combination", {"keys": ["cmd", "l"]}, 1000, 1000) == \
        {"type": "key", "keys": ["cmd", "l"]}


def test_scroll_document_direction_to_delta_at_center():
    out = translate_call("scroll_document", {"direction": "down"}, 1000, 800)
    assert out["type"] == "scroll" and out["x"] == 500 and out["y"] == 400
    assert out["dy"] < 0 and out["dx"] == 0  # 'down' → negative dy


def test_scroll_at_uses_anchor_and_magnitude():
    out = translate_call("scroll_at", {"x": 500, "y": 500, "direction": "up",
                                       "magnitude_in_pixels": 300}, 1000, 1000)
    assert out == {"type": "scroll", "x": 500, "y": 500, "dx": 0, "dy": 300}


def test_drag_and_drop_uses_destination_keys():
    # Real arg keys are x/y + destination_x/destination_y (NOT from_/to_).
    out = translate_call("drag_and_drop",
                         {"x": 0, "y": 0, "destination_x": 500, "destination_y": 500},
                         1000, 1000)
    assert out == {"type": "drag", "from_x": 0, "from_y": 0, "to_x": 500, "to_y": 500}


def test_go_back_forward_are_browser_shortcuts():
    assert translate_call("go_back", {}, 1000, 1000) == {"type": "key", "keys": ["cmd", "["]}
    assert translate_call("go_forward", {}, 1000, 1000) == {"type": "key", "keys": ["cmd", "]"]}


def test_wait_5_seconds():
    assert translate_call("wait_5_seconds", {}, 1000, 1000) == {"type": "wait", "ms": 5000}


def test_custom_run_shell_passthrough():
    assert translate_call("run_shell", {"command": "ls"}, 1000, 1000) == \
        {"type": "run_shell", "command": "ls"}


def test_open_web_browser_maps_to_open_app():
    assert translate_call("open_web_browser", {}, 1000, 1000) == {"type": "open_app", "name": "Safari"}


def test_coordinates_clamp_at_999_grid():
    # 999 is the top of the normalized grid; it maps to the far edge, not past it.
    out = translate_call("click_at", {"x": 999, "y": 0}, 1000, 1000)
    assert out["x"] == 999


def test_unknown_returns_none():
    assert translate_call("frobnicate", {}, 1000, 1000) is None


# ── navigate: only http(s) with a host (NSWorkspace.open would open ANY scheme)

import pytest  # noqa: E402

from agent_host.computer_use.translate import (  # noqa: E402
    NAVIGATE_REFUSED_ERROR,
    normalize_navigate_url,
    refusal_reason,
)


@pytest.mark.parametrize("url", [
    "file:///etc/passwd",
    "file:/Users/me/secret.txt",
    "javascript:alert(1)",
    "JavaScript:alert(document.cookie)",
    "x-apple.systempreferences:com.apple.preference.security",
    "smb://fileserver/share",
    "zoommtg://zoom.us/join?confno=1",
    "data:text/html,<script>1</script>",
    "mailto:a@b.com",
    "ftp://example.com",
    "https://",
    "http:/missing-slash",
    "//scheme-relative.example",
    "localhost:8080",
    "",
    "   ",
    "https://exa\nmple.com",
])
def test_navigate_refuses_non_web_urls(url):
    assert normalize_navigate_url(url) is None
    assert translate_call("navigate", {"url": url}, 1000, 1000) is None


def test_navigate_refusal_reason_is_model_visible():
    assert refusal_reason("navigate", {"url": "file:///x"}) == NAVIGATE_REFUSED_ERROR
    assert "NOT executed" in NAVIGATE_REFUSED_ERROR


@pytest.mark.parametrize("url,expected", [
    ("https://en.wikipedia.org/wiki/Mouse", "https://en.wikipedia.org/wiki/Mouse"),
    ("http://example.com", "http://example.com"),
    ("HTTPS://Example.com", "HTTPS://Example.com"),
    ("  https://ok.example  ", "https://ok.example"),
    ("example.com/path?q=1", "https://example.com/path?q=1"),
])
def test_navigate_allows_web_urls(url, expected):
    assert normalize_navigate_url(url) == expected
    assert translate_call("navigate", {"url": url}, 1000, 1000) == {"type": "navigate", "url": expected}


def test_navigate_non_string_url_refused():
    assert translate_call("navigate", {"url": 42}, 1000, 1000) is None
    assert translate_call("navigate", {}, 1000, 1000) is None


def test_run_shell_empty_command_refused():
    assert translate_call("run_shell", {"command": "   "}, 1000, 1000) is None
    assert translate_call("run_shell", {}, 1000, 1000) is None
