# tests/unit/test_computer_use_translate.py
from agent_host.computer_use.translate import translate_call


def test_click_at_is_denormalized():
    assert translate_call("click_at", {"x": 500, "y": 250}, 1440, 900) == \
        {"type": "click", "x": 720, "y": 225, "button": "left", "count": 1}


def test_type_text_at_carries_enter():
    assert translate_call("type_text_at", {"x": 0, "y": 0, "text": "hi", "press_enter": True}, 1000, 1000) == \
        {"type": "type_text", "x": 0, "y": 0, "text": "hi", "press_enter": True}


def test_custom_run_shell_passthrough():
    assert translate_call("run_shell", {"command": "ls"}, 1000, 1000) == {"type": "run_shell", "command": "ls"}


def test_open_web_browser_maps_to_open_app():
    assert translate_call("open_web_browser", {}, 1000, 1000) == {"type": "open_app", "name": "Safari"}


def test_unknown_returns_none():
    assert translate_call("frobnicate", {}, 1000, 1000) is None
