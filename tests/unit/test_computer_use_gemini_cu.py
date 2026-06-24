# tests/unit/test_computer_use_gemini_cu.py
from agent_host.computer_use.gemini_cu import parse_response
from agent_host.computer_use.ports import CUTurn


class _Part:
    def __init__(self, text=None, fc=None):
        self.text = text
        self.function_call = fc


class _FC:
    def __init__(self, name, args):
        self.name = name
        self.args = args


class _Resp:
    def __init__(self, parts):
        self.candidates = [type("C", (), {"content": type("X", (), {"parts": parts})})]


def test_parse_extracts_text_and_calls():
    r = _Resp([_Part(text="I will click"), _Part(fc=_FC("click_at", {"x": 1, "y": 2}))])
    turn = parse_response(r)
    assert turn.text == "I will click" and turn.calls == [("click_at", {"x": 1, "y": 2})] and not turn.done


def test_parse_done_when_text_only():
    r = _Resp([_Part(text="Finished.")])
    turn = parse_response(r)
    assert turn.done and turn.text == "Finished."
