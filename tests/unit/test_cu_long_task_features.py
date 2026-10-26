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
from tests.unit.cu_live_fakes import Harness, act, done, el, ok_result, screen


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


_ROUTINE_EXPECT = {"bundle": "com.apple.TextEdit", "window": "Untitled"}


def type_step(label, text, role="AXTextField", **args):
    return {
        "action": "type_text",
        "args": {"selector": selector(label, role), "text": text, **args},
        "expect": dict(_ROUTINE_EXPECT),
    }


def form_state(*, password_secure=False):
    return screen(
        el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0)),
        el(2, "AXTextField", "City", (100.0, 140.0, 200.0, 24.0)),
        el(3, "AXTextField", "Pin", (100.0, 180.0, 200.0, 24.0), secure=password_secure),
    )


@pytest.mark.asyncio
async def test_routine_types_into_two_fields():
    steps = [type_step("Name", "Ada"), type_step("City", "London", mode="replace_all")]
    typed = [
        ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada")),
        ok_result(after=el(2, "AXTextField", "City", (100.0, 140.0, 200.0, 24.0), value="London")),
    ]
    h = Harness([act("sequence", steps=steps), done("Name")], [form_state()], results=typed)
    assert (await h.run()).ok
    assert [(p["type"], p["text"]) for p in h.actuator.payloads] == [
        ("type_text", "Ada"),
        ("type_text", "London"),
    ]
    assert h.actuator.payloads[1]["mode"] == "replace_all"
    assert len(h.reasoner.calls) == 2  # one sequence + final done, no per-field model call


def test_sequence_type_text_schema_allows_text_and_mode():
    from agent_host.computer_use.actions import function_declarations

    declaration = next(d for d in function_declarations() if d["name"] == "sequence")
    item = declaration["parameters"]["properties"]["steps"]["items"]["properties"]
    assert "type_text" in item["action"]["enum"]
    args = item["args"]["properties"]
    assert args["text"]["type"] == "string"
    assert set(args["mode"]["enum"]) == {"insert", "replace_all"}


def test_routine_rejects_secure_field():
    steps = [type_step("Name", "Ada"), type_step("Pin", "1234")]
    # The pin field is secure on the screen the routine is planned on: refused outright.
    with pytest.raises(InvalidAction):
        validate_action("sequence", {"intent": "fill", "steps": steps}, form_state(password_secure=True))
    # The same plan is accepted when nothing secure is on screen at planning time ...
    assert validate_action("sequence", {"intent": "fill", "steps": steps}, form_state())


@pytest.mark.asyncio
async def test_routine_stops_when_a_later_target_turns_secure():
    steps = [type_step("Name", "Ada"), type_step("Pin", "1234")]
    typed = [ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada"))]
    # ... but the second step re-resolves on the live screen: a secure Pin is never typed.
    h = Harness(
        [act("sequence", steps=steps), done("Name")],
        [form_state(), form_state(), form_state(password_secure=True)],
        results=typed,
    )
    assert (await h.run()).ok
    assert [p["text"] for p in h.actuator.payloads] == ["Ada"]
    assert not h.prompt.asked
    # Refused by the routine's own secure-field check, before any guard card could be raised.
    assert any("secure field" in item.note for item in h.history(1))


@pytest.mark.parametrize(
    "extra",
    [
        {"text": "a\nb"},
        {"text": "a\rb"},
        {"text": "a\tb"},
        {"text": "a\r\nb"},
        {"text": "x\n"},
        {"mode": "replace_selection"},
        {"mode": "append"},
        {"element_id": 1},
        {"x": 5, "y": 5},
        {"extra": "x"},
    ],
)
def test_routine_rejects_newline_or_tab(extra):
    clean = [type_step("Name", "Ada"), type_step("City", "ok")]
    assert validate_action("sequence", {"intent": "fill", "steps": clean}, form_state())
    bad = type_step("City", "ok")
    bad["args"].update(extra)
    steps = [type_step("Name", "Ada"), bad]
    with pytest.raises(InvalidAction):
        validate_action("sequence", {"intent": "fill", "steps": steps}, form_state())


def test_routine_type_step_rejects_missing_or_non_string_text():
    ok = type_step("Name", "Ada")
    assert validate_action("sequence", {"intent": "f", "steps": [ok, ok]}, form_state())
    for args in ({"selector": selector("Name", "AXTextField")},
                 {"selector": selector("Name", "AXTextField"), "text": 5}):
        step = {"action": "type_text", "args": args, "expect": dict(_ROUTINE_EXPECT)}
        with pytest.raises(InvalidAction):
            validate_action(
                "sequence", {"intent": "fill", "steps": [step, type_step("City", "x")]}, form_state()
            )


class _RecordingGuard(Guard):
    def __init__(self):
        super().__init__()
        self.checked = []

    def check(self, action, state):
        self.checked.append((action.name, action.args.get("text")))
        return super().check(action, state)


@pytest.mark.asyncio
async def test_routine_type_step_still_guarded():
    guard = _RecordingGuard()
    steps = [type_step("Name", "Ada"), type_step("City", "London")]
    typed = [
        ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada")),
        ok_result(after=el(2, "AXTextField", "City", (100.0, 140.0, 200.0, 24.0), value="London")),
    ]
    h = Harness(
        [act("sequence", steps=steps), done("Name")], [form_state()], results=typed, guard=guard
    )
    assert (await h.run()).ok
    # Guard.check ran for every typed step (queue pop and again at the act itself) ...
    for text in ("Ada", "London"):
        assert guard.checked.count(("type_text", text)) >= 2
    # ... and each one went fresh-perceive (pre-check), audit, then act, never act first.
    kinds = [kind for kind, _ in h.log.events]
    acts = [i for i, kind in enumerate(kinds) if kind == "act"]
    assert len(acts) == 2
    for i in acts:
        assert kinds[i - 1] == "perceive" and kinds[i - 2] == "audit"
        assert kinds[i - 3] == "perceive"
        assert h.log.events[i - 2][1]["action"] == "type_text"


@pytest.mark.asyncio
async def test_routine_type_step_into_guarded_field_stops_the_queue():
    guard = _RecordingGuard()
    steps = [type_step("Name", "Ada"), type_step("Password", "hunter2")]
    state = screen(
        el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0)),
        el(2, "AXTextField", "Password", (100.0, 140.0, 200.0, 24.0)),
    )
    typed = [ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada"))]
    h = Harness([act("sequence", steps=steps), done("Name")], [state], results=typed, guard=guard)
    assert (await h.run()).ok
    # The guard flagged the credential field, so the routine stopped: nothing typed, no card.
    assert [p["text"] for p in h.actuator.payloads] == ["Ada"]
    assert ("type_text", "hunter2") in guard.checked
    assert not h.prompt.asked


@pytest.mark.asyncio
@pytest.mark.parametrize("scope", [
    # A research scope never types outside a browser on an approved host.
    {"mode": "research", "hosts": ["example.com"]},
    # A document-edit scope for another window of the same app.
    {"mode": "document_edit", "apps": ["com.apple.TextEdit"], "windows": ["Notes.txt"]},
])
async def test_queued_routine_type_step_is_refused_by_a_restrictive_scope(scope):
    # Final review M6 (A6 ledger): a queued type step goes through the same scope check as
    # a planned one; nothing is typed and the refusal is audited.
    from agent_host.contracts.types.computer_scope import TaskScope

    steps = [type_step("Name", "Ada"), type_step("City", "London")]
    h = Harness([act("sequence", steps=steps), done("Name")], [form_state()])
    h.session._scope = TaskScope.from_mapping(scope)
    assert (await h.run()).ok
    assert h.actuator.payloads == []
    denied = [r for r in h.audits if r["type"] == "computer_scope_denied"]
    assert denied and denied[0]["action"] == "type_text"
    assert not h.prompt.asked
    assert any("scope" in item.note for item in h.history(1) if item.action.name == "type_text")


@pytest.mark.asyncio
async def test_queued_routine_type_step_is_refused_by_the_exact_window_title_precheck():
    # Final review M6: the fresh pre-check of a queued type step compares the window title
    # exactly; one trailing space is another window, so nothing is typed.
    retitled = replace(form_state(), window_title="Untitled ")
    steps = [type_step("Name", "Ada"), type_step("City", "London")]
    h = Harness([act("sequence", steps=steps), done("Name")], [form_state(), retitled])
    assert (await h.run()).ok
    assert h.actuator.payloads == []
    refused = [i for i in h.history(1) if i.action.name == "type_text"]
    assert refused and not refused[0].ok and "changed" in refused[0].note
    assert h.history(1)[-1].note.startswith("Routine stopped")
    assert h.reasoner.calls[1]["state"].window_title == "Untitled "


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


# --- A8: routine steps in the model's history ------------------------------------------------


@pytest.mark.asyncio
async def test_sequence_plan_line_withholds_step_text_in_step_mode():
    from agent_host.computer_use.reasoner import _history_text

    steps = [type_step("Name", "Ada-secret"), type_step("City", "London-secret")]
    h = Harness([act("sequence", steps=steps), done("Name")], [form_state()])
    h.session.controls.set_mode("step")  # the plan itself is then recorded, not queued
    assert (await h.run()).ok
    plan = h.history(1)[0]
    assert plan.action.name == "sequence" and "step mode" in plan.note
    rendered = _history_text(h.history(1))
    assert "secret" not in rendered
    assert rendered.count("[text withheld, 10 chars]") == 1  # Ada-secret
    assert rendered.count("[text withheld, 13 chars]") == 1  # London-secret


@pytest.mark.asyncio
async def test_executed_routine_type_step_text_shown_for_plain_field():
    from agent_host.computer_use.reasoner import _history_text

    steps = [type_step("Name", "Ada"), type_step("City", "London", mode="replace_all")]
    typed = [
        ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada")),
        ok_result(after=el(2, "AXTextField", "City", (100.0, 140.0, 200.0, 24.0), value="London")),
    ]
    h = Harness([act("sequence", steps=steps), done("Name")], [form_state()], results=typed)
    assert (await h.run()).ok
    items = [i for i in h.history(1) if i.action.name == "type_text"]
    assert [i.action.args["text"] for i in items] == ["Ada", "London"]
    assert not any(i.text_withheld for i in items)
    rendered = _history_text(h.history(1))
    assert '"text": "Ada"' in rendered and '"text": "London"' in rendered
    assert "withheld" not in rendered


@pytest.mark.asyncio
@pytest.mark.parametrize("field", ["secure", "credential_label"])
async def test_executed_routine_type_step_withheld_for_secure_field(field):
    from agent_host.computer_use.reasoner import _history_text

    secret = "hunter2-correct-horse"
    if field == "secure":
        label = "Pin"
        later = form_state(password_secure=True)  # secure by the time its step comes up
        states = [form_state(), form_state(), later]
    else:
        label = "Password"  # the guard classifies the step as a credential
        later = screen(
            el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0)),
            el(2, "AXTextField", "Password", (100.0, 140.0, 200.0, 24.0)),
        )
        states = [later]
    steps = [type_step("Name", "Ada"), type_step(label, secret)]
    typed = [ok_result(after=el(1, "AXTextField", "Name", (100.0, 100.0, 200.0, 24.0), value="Ada"))]
    h = Harness([act("sequence", steps=steps), done("Name")], states, results=typed)
    assert (await h.run()).ok
    # The step never types, and wherever its text could surface it is withheld.
    assert [p["text"] for p in h.actuator.payloads] == ["Ada"]
    for call in range(len(h.reasoner.calls)):
        items = h.history(call)
        assert secret not in _history_text(items)
        assert all(i.text_withheld for i in items if secret in str(i.action.args))
