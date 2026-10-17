# tests/unit/test_computer_use_gemini_cu.py
"""Reasoner internals: response parsing (incl. safety lifting), multi-turn
contents assembly, and delegation to the EXISTING client (no client of its
own)."""
import asyncio
import base64

from agent_host.computer_use.gemini_cu import (
    CUSTOM_FUNCTIONS,
    EXCLUDED_PREDEFINED,
    GeminiComputerUseReasoner,
    build_contents,
    parse_response,
)
from agent_host.computer_use.types import CallOutcome, Exchange, Screenshot, Transcript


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
    assert turn.text == "I will click"
    assert turn.calls == [("click_at", {"x": 1, "y": 2})]
    assert not turn.done


def test_parse_done_when_text_only():
    turn = parse_response(_Resp([_Part(text="Finished.")]))
    assert turn.done and turn.text == "Finished."


def test_parse_ask_user_becomes_ternary_outcome():
    # ask_user is a custom function, but it's a SPOKEN QUESTION not an action —
    # it must not land in calls, and the turn's kind is 'ask_user'.
    r = _Resp([_Part(fc=_FC("ask_user", {"question": "Which one?"}))])
    turn = parse_response(r)
    assert turn.ask_user == "Which one?"
    assert turn.calls == []
    assert turn.done is False
    assert turn.kind == "ask_user"


def test_parse_lifts_safety_decision_out_of_args():
    sd = {"decision": "require_confirmation", "explanation": "risky"}
    r = _Resp([_Part(fc=_FC("click_at", {"x": 1, "y": 2, "safety_decision": sd}))])
    turn = parse_response(r)
    # safety_decision is pulled OUT of the executable args and surfaced separately
    assert turn.calls == [("click_at", {"x": 1, "y": 2})]
    # ...tagged with the call's index so the ack can go on exactly that call
    assert turn.safety == [{"function": "click_at", "decision": sd, "index": 0}]


def test_parse_safety_index_points_at_the_right_call():
    sd = {"decision": "require_confirmation", "explanation": "buy"}
    r = _Resp([
        _Part(fc=_FC("click_at", {"x": 1, "y": 2})),
        _Part(fc=_FC("click_at", {"x": 3, "y": 4, "safety_decision": sd})),
    ])
    turn = parse_response(r)
    assert turn.safety == [{"function": "click_at", "decision": sd, "index": 1}]


def _img_b64(tag):
    return base64.b64encode(tag.encode()).decode()


def test_build_contents_first_turn_is_task_plus_screenshot():
    t = Transcript(initial=Screenshot(_img_b64("shot0"), 1280, 800))
    contents = build_contents("open safari", t)
    assert len(contents) == 1
    c0 = contents[0]
    assert c0.role == "user"
    # first part is the task text
    assert getattr(c0.parts[0], "text", None) == "open safari"


def test_build_contents_multi_turn_has_model_and_function_response():
    t = Transcript(
        initial=Screenshot(_img_b64("shot0"), 1280, 800),
        exchanges=[Exchange(calls=[("click_at", {"x": 1, "y": 2})],
                            result_screenshot=Screenshot(_img_b64("shot1"), 1280, 800))],
    )
    contents = build_contents("do it", t)
    roles = [c.role for c in contents]
    # user(task+shot0), model(function_call), user(function_response+shot1)
    assert roles == ["user", "model", "user"]
    model_turn = contents[1]
    assert getattr(model_turn.parts[0], "function_call", None) is not None
    resp_turn = contents[2]
    assert getattr(resp_turn.parts[0], "function_response", None) is not None


def test_build_contents_acknowledges_safety_only_on_approved_call():
    t = Transcript(
        initial=Screenshot(_img_b64("shot0"), 1280, 800),
        exchanges=[Exchange(calls=[("click_at", {"x": 1, "y": 2}), ("click_at", {"x": 5, "y": 5})],
                            result_screenshot=Screenshot(_img_b64("shot1"), 1280, 800),
                            outcomes=[CallOutcome(safety_acknowledged=True), CallOutcome()])],
    )
    contents = build_contents("do it", t)
    first = contents[2].parts[0].function_response
    second = contents[2].parts[1].function_response
    assert first.response.get("safety_acknowledgement") is True
    assert "safety_acknowledgement" not in second.response


def test_build_contents_never_acknowledges_by_default():
    t = Transcript(
        initial=Screenshot(_img_b64("shot0"), 1280, 800),
        exchanges=[Exchange(calls=[("click_at", {"x": 1, "y": 2})],
                            result_screenshot=Screenshot(_img_b64("shot1"), 1280, 800))],
    )
    fr = build_contents("do it", t)[2].parts[0].function_response
    assert "safety_acknowledgement" not in fr.response
    assert "error" not in fr.response


def test_build_contents_reports_declined_call_without_ack():
    t = Transcript(
        initial=Screenshot(_img_b64("shot0"), 1280, 800),
        exchanges=[Exchange(calls=[("run_shell", {"command": "rm -rf ~/x"})],
                            result_screenshot=Screenshot(_img_b64("shot1"), 1280, 800),
                            outcomes=[CallOutcome(executed=False, error="The user DENIED this")])],
    )
    fr = build_contents("do it", t)[2].parts[0].function_response
    assert fr.response["error"] == "The user DENIED this"
    assert "safety_acknowledgement" not in fr.response
    assert fr.response["url"]  # browser model still requires a url field


def test_build_contents_appends_interjection():
    t = Transcript(initial=Screenshot(_img_b64("shot0"), 1280, 800))
    contents = build_contents("task", t, user_interjection="actually check AMD")
    last = contents[-1]
    assert last.role == "user"
    assert "AMD" in getattr(last.parts[0], "text", "")


def test_reasoner_delegates_to_existing_client_no_own_client():
    captured = {}

    class FakeExistingClient:
        async def computer_use_generate(self, contents, **kwargs):
            captured["contents"] = contents
            captured["kwargs"] = kwargs
            return _Resp([_Part(fc=_FC("navigate", {"url": "https://x"}))])

    reasoner = GeminiComputerUseReasoner(FakeExistingClient())
    t = Transcript(initial=Screenshot(_img_b64("s0"), 100, 100))
    turn = asyncio.run(reasoner.next_actions("go", t))

    assert turn.calls == [("navigate", {"url": "https://x"})]
    # it passed our system instruction + custom functions + exclusions through
    assert captured["kwargs"]["custom_functions"] == CUSTOM_FUNCTIONS
    assert captured["kwargs"]["excluded_predefined_functions"] == EXCLUDED_PREDEFINED
    assert "GROUND BEFORE ANSWERING" in captured["kwargs"]["system_instruction"]
