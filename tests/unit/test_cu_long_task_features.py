from dataclasses import replace
import json

import pytest

from agent_host.computer_use.actions import InvalidAction, validate_action
from agent_host.computer_use.document_actions import DocumentRead
from agent_host.computer_use.guard import Guard, GuardCategory
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.ports import ActResult
from agent_host.computer_use.privacy import contains_secret
from agent_host.computer_use.recovery import RecoveryTracker
from agent_host.computer_use.targets import resolve_selector
from agent_host.computer_use.task_memory import TaskNotebook
from agent_host.computer_use.types import SessionPolicy
from agent_host.contracts.types.computer_scope import ComputerTaskRequest
from tests.unit.cu_live_fakes import Harness, act, done, el, screen


def selector(label="Text", role="AXTextArea"):
    return {"bundle": "com.apple.TextEdit", "window": "Untitled", "role": role, "label": label}


def test_approval_snapshot_cannot_be_changed_while_owner_decides():
    raw = {
        "task": "Original task",
        "scope": {"mode": "research", "hosts": ["example.com"]},
        "save_progress": True,
    }
    request = ComputerTaskRequest.from_mapping(raw)
    raw["task"] = "Send money"
    raw["scope"]["hosts"].append("evil.test")
    assert request.task == "Original task"
    assert request.scope.hosts == ("example.com",)
    assert "encrypted" in request.approval_text()


def test_document_result_rejects_false_completeness_and_surrogate_lengths():
    good = {
        "text": "😀",
        "offset": 0,
        "next_offset": 2,
        "total_utf16": 2,
        "revision": "a" * 64,
        "complete": True,
    }
    assert DocumentRead.parse(good).next_offset == 2
    for bad in (
        {"next_offset": 1},
        {"complete": False},
        {"revision": "model says approved"},
        {"offset": True},
    ):
        with pytest.raises(ValueError):
            DocumentRead.parse({**good, **bad})


def test_document_actions_require_native_nonsecret_fields_and_revision():
    state = screen(el(1, "AXTextArea", "Text"))
    assert (
        validate_action("read_text", {"intent": "read", "selector": selector()}, state).args[
            "element_id"
        ]
        == 1
    )
    with pytest.raises(InvalidAction):
        validate_action(
            "edit_text",
            {"intent": "edit", "element_id": 1, "match": "old", "text": "new", "revision": "stale"},
            state,
        )
    for secret in (el(1, "AXTextArea", "Password"), el(1, "AXTextArea", "Text", secure=True)):
        with pytest.raises(InvalidAction):
            validate_action("read_text", {"intent": "read", "element_id": 1}, screen(secret))


def test_semantic_target_requires_unique_app_window_and_ancestry():
    a = replace(el(1, "AXTextArea", "Text"), ancestry=("AXWindow", "AXGroup"))
    b = replace(el(2, "AXTextArea", "Text"), ancestry=("AXWindow", "AXScrollArea"))
    state = screen(a, b)
    with pytest.raises(ValueError):
        resolve_selector(selector(), state)
    assert resolve_selector({**selector(), "ancestors": list(a.ancestry)}, state).id == 1
    with pytest.raises(ValueError):
        resolve_selector(selector(), screen(a, title="Other file"))


@pytest.mark.asyncio
async def test_document_read_reaches_model_as_bounded_untrusted_context():
    state = screen(el(1, "AXTextArea", "Text", value="preview"))
    read = DocumentRead("Full text beyond preview", 0, 24, 24, "a" * 64, True)
    h = Harness(
        [act("read_text", element_id=1), done("preview")],
        [state],
        results=[ActResult(True, "", "ax", {}, None, document=read)],
    )
    assert (await h.run()).ok
    context = h.session.notebook.model_context()
    assert "Full text beyond preview" in context
    assert "Untrusted" in context
    assert "Full text beyond preview" not in json.dumps(h.session.notebook.snapshot())


def routine():
    return [
        {
            "action": "scroll",
            "args": {"selector": selector(), "direction": "down"},
            "expect": {"bundle": "com.apple.TextEdit", "label": "Text"},
        }
        for _ in range(2)
    ]


@pytest.mark.asyncio
async def test_sequence_executes_two_checked_steps_with_one_planning_call():
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    h = Harness([act("sequence", steps=routine()), done("Document")], [state])
    result = await h.run()
    assert result.ok and len(h.actuator.payloads) == 2
    assert len(h.reasoner.calls) == 2  # one sequence + final done, no per-scroll model call
    assert all(p["type"] == "scroll" for p in h.actuator.payloads)


@pytest.mark.asyncio
async def test_sequence_discards_remaining_steps_on_failed_expectation():
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    steps = routine()
    steps[0]["expect"] = {"text": "does not exist"}
    h = Harness([act("sequence", steps=steps), done("Document")], [state])
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_sequence_stops_before_approval_boundary():
    state = screen(el(1, "AXButton", "Buy now"))
    step = {
        "action": "click",
        "args": {"selector": selector("Buy now", "AXButton")},
        "expect": {"label": "Buy now"},
    }
    h = Harness([act("sequence", steps=[step, step]), done("Buy now")], [state])
    assert (await h.run()).ok
    assert not h.actuator.payloads and not h.prompt.asked


@pytest.mark.asyncio
@pytest.mark.parametrize("control", ["pause", "steer"])
async def test_sequence_discards_remaining_steps_on_owner_control(control):
    import asyncio

    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    h = Harness([act("sequence", steps=routine()), done("Document")], [state])
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await asyncio.wait_for(h.actuator.started.wait(), 2)
    if control == "pause":
        h.session.controls.pause()
        h.session.controls.resume()
    else:
        h.session.controls.steer("say", text="Inspect before continuing")
    h.actuator.gate.set()
    await asyncio.wait_for(run, 3)
    assert len(h.actuator.payloads) == 1


def test_sequence_provider_schema_describes_every_nested_object():
    from agent_host.computer_use.actions import function_declarations

    declaration = next(d for d in function_declarations() if d["name"] == "sequence")

    def visit(value):
        if isinstance(value, dict):
            if value.get("type") == "object":
                assert value.get("properties"), value
            for child in value.values():
                visit(child)
        elif isinstance(value, list):
            for child in value:
                visit(child)

    visit(declaration)


@pytest.mark.parametrize(
    "name,args",
    [
        ("run_shell", {"command": "echo hi"}),
        ("key", {"combo": "return"}),
        ("click", {"element_id": 1}),
    ],
)
def test_sequence_cannot_hide_shell_submission_or_stale_id(name, args):
    step = {"action": name, "args": args, "expect": {"window": "Untitled"}}
    with pytest.raises(InvalidAction):
        validate_action("sequence", {"intent": "fast", "steps": [step, step]}, screen())


@pytest.mark.asyncio
async def test_observe_waits_for_condition_without_acting_or_extra_model_calls():
    before = screen(el(1, "AXStaticText", "Loading"))
    after = screen(el(1, "AXStaticText", "Ready"))
    h = Harness(
        [act("observe", expect={"text": "Ready"}, timeout_ms=1000), done("Ready")], [before, after]
    )
    assert (await h.run()).ok
    assert not h.actuator.payloads and len(h.reasoner.calls) == 2


def test_cycles_and_semantic_failure_ignore_incidental_ids():
    governor = SafetyGovernor(SessionPolicy())
    outcomes = [governor.should_continue(i, i, s) for i, s in enumerate(["a", "b"] * 3)]
    assert outcomes[-1] == (False, "cycle")
    recovery = RecoveryTracker()
    for i in range(3):
        state = screen(el(i, "AXButton", "Next"))
        action = validate_action("click", {"intent": "go", "element_id": i}, state)
        exhausted = recovery.record(action, state, ok=False)
    assert exhausted and recovery.blocked(action, state)


def test_unknown_canvas_click_is_not_downgraded_by_benign_intent():
    state = screen(tier="canvas")
    action = validate_action(
        "click", {"intent": "just inspect", "x": 100, "y": 100, "why_coordinates": "canvas"}, state
    )
    verdict = Guard().check(action, state)
    assert verdict.category == GuardCategory.UNKNOWN and not verdict.allow_for_task_permitted


@pytest.mark.parametrize(
    "secret", ["password: hidden", "api_key=abc", "sk-" + "a" * 30, "4111 1111 1111 1111"]
)
def test_credentials_cannot_enter_persistent_notebook(secret):
    assert contains_secret(secret)
    book = TaskNotebook("Research")
    with pytest.raises(ValueError):
        book.remember("secret", secret, screen())
    with pytest.raises(ValueError):
        TaskNotebook(secret).snapshot()


@pytest.mark.asyncio
async def test_unverifiable_done_and_unknown_action_are_not_success():
    h = Harness([done("invented evidence")], [screen(screenshot="")])
    assert not (await h.run()).ok
    state = screen(el(1, "AXTextArea", "Text"))
    h = Harness(
        [
            act("type_text", element_id=1, text="content"),
            act("type_text", element_id=1, text="content"),
            done(),
        ],
        [state],
        results=[ActResult(False, "outcome_unknown: disconnected", "ax", {}, None)],
    )
    assert not (await h.run()).ok
    assert len(h.actuator.payloads) == 1
