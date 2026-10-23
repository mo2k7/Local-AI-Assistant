"""Replay the reported fullscreen/View/Escape loop without any desktop or model IO."""

from dataclasses import asdict, replace
import json

import pytest

from agent_host.computer_use.actions import validate_action
from agent_host.computer_use.governor import SafetyGovernor
from agent_host.computer_use.reasoner import build_contents
from agent_host.computer_use.recovery import RecoveryTracker
from agent_host.computer_use.screen_state import parse_screen_state
from agent_host.computer_use.targets import expectation_met
from agent_host.computer_use.types import SessionPolicy
from tests.unit.cu_live_fakes import Harness, act, done, el, ok_result, screen


def window_state(fullscreen=None, *, menu=False, url=""):
    elements = [
        replace(el(1, "AXMenuBarItem", "View"), ancestry=("AXMenuBar",)),
        el(2, "AXStaticText", "Hubble research"),
    ]
    if menu:
        elements.append(el(3, "AXMenuItem", "Exit Full Screen"))
    payload = asdict(screen(*elements, app="Safari", bundle="com.apple.Safari", url=url))
    payload.pop("perceive_id")
    payload["window_fullscreen"] = fullscreen
    return parse_screen_state(json.loads(json.dumps(payload)))


@pytest.mark.parametrize("value", [True, False, None])
def test_native_fullscreen_state_reaches_planner(value):
    state = window_state(value)
    parts = build_contents("Research Hubble", state, [], ["Make Safari full screen"])
    text = "\n".join(p.get("text", "") for p in parts[0]["parts"])
    expected = "unknown" if value is None else str(value).lower()
    assert f"Window fullscreen: {expected}" in text


@pytest.mark.parametrize("value", ["true", 1, [], {}])
def test_fullscreen_state_rejects_coerced_or_untrusted_values(value):
    with pytest.raises(ValueError, match="window_fullscreen"):
        window_state(value)


def test_fullscreen_is_observable_even_when_geometry_and_elements_do_not_change():
    assert window_state(True).fingerprint() != window_state(False).fingerprint()
    assert expectation_met({"fullscreen": "true"}, window_state(True))
    assert not expectation_met({"fullscreen": "false"}, window_state(True))
    assert not expectation_met({"fullscreen": "false"}, window_state(None))
    action = validate_action("observe", {"intent": "Wait for fullscreen",
                                       "expect": {"fullscreen": "true"}}, window_state(False))
    assert action.args["expect"] == {"fullscreen": "true"}
    with pytest.raises(ValueError):
        expectation_met({"fullscreen": "yes"}, window_state(True))


def test_cycle_block_survives_renumbering_but_leaves_escape_and_other_pages_available():
    tracker = RecoveryTracker()
    closed, opened = window_state(True), window_state(True, menu=True)
    click = validate_action("click", {"intent": "Open View", "element_id": 1}, closed)
    escape = validate_action("key", {"intent": "Close menu", "combo": "escape"}, opened)
    tracker.record_transition(click, closed)
    tracker.record_transition(escape, opened)
    tracker.block_cycle(2)
    renumbered = replace(closed, elements=tuple(replace(e, id=e.id + 10)
                                              for e in closed.elements))
    again = validate_action("click", {"intent": "Other phrasing", "element_id": 11}, renumbered)
    assert tracker.cycle_blocked(again, renumbered)
    assert not tracker.cycle_blocked(escape, opened)
    assert not tracker.cycle_blocked(click, replace(closed, url="https://science.nasa.gov"))


def test_cycle_recovery_is_once_only_and_preserves_stop_and_budgets():
    governor = SafetyGovernor(SessionPolicy(max_steps=50, max_agent_seconds=60))
    assert not governor.recover_cycle()
    for key in ["a", "b"] * 3:
        last = governor.should_continue(1, 1, key)
    assert last == (False, "cycle")
    assert governor.recover_cycle()
    assert governor.should_continue(50, 1, "new") == (False, "max_steps")
    assert governor.should_continue(2, 60, "new") == (False, "max_agent_seconds")
    for key in ["c", "d"] * 3:
        last = governor.should_continue(2, 2, key)
    assert last == (False, "cycle")
    assert not governor.recover_cycle()
    governor.stop()
    assert not governor.recover_cycle()
    assert governor.should_continue(2, 2, "new") == (False, "killed")


@pytest.mark.asyncio
async def test_fullscreen_observation_waits_for_native_state_without_toggling():
    h = Harness([act("observe", expect={"fullscreen": "true"}), done("Hubble research")],
                [window_state(False), window_state(False), window_state(True)])
    outcome = await h.run()
    assert outcome.ok, outcome.error
    assert not h.actuator.payloads
    assert h.screen.count >= 3


def test_older_perception_is_unknown_and_owner_directions_remain_persistent():
    raw = asdict(window_state())
    raw.pop("window_fullscreen", None)
    raw.pop("perceive_id")
    old = parse_screen_state(json.loads(json.dumps(raw)))
    assert old.window_fullscreen is None
    prompt = build_contents("Research", old, [], ["Keep OWNER NOTE", "Make Safari full screen"])
    text = "\n".join(part.get("text", "") for part in prompt[0]["parts"])
    assert "Persistent owner directions" in text
    assert 'User said: "Keep OWNER NOTE"' in text
    assert 'User said: "Make Safari full screen"' in text


def cycle_harness(steps, *, policy=None):
    h = Harness(steps, [window_state()], decisions=["once"], policy=policy)
    world = {"fullscreen": False, "menu": False, "url": ""}

    async def perceive(*, want_image=True):
        h.screen.count += 1
        return window_state(**world)

    async def execute(payload, *, perceive_id=None):
        h.actuator.payloads.append(payload)
        if payload["type"] == "key" and payload["combo"] == "cmd+ctrl+f":
            world["fullscreen"] = not world["fullscreen"]
        elif payload["type"] == "click":
            world["menu"] = True
        elif payload["type"] == "key" and payload["combo"] == "escape":
            world["menu"] = False
        elif payload["type"] == "navigate":
            world["url"] = payload["url"]
        return ok_result()

    h.screen.perceive = perceive
    h.actuator.act = execute
    h.session.add_steering("Make Safari full screen, then continue the research")
    return h


@pytest.mark.asyncio
async def test_fullscreen_menu_cycle_replans_and_continues_without_replaying_loop():
    h = cycle_harness([
        act("key", combo="cmd+ctrl+f"),
        *[step for _ in range(3) for step in (act("click", element_id=1),
                                            act("key", combo="escape"))],
        act("click", element_id=1),  # Reopening the same loop must send no input.
        act("navigate", url="https://science.nasa.gov/mission/hubble/"),
        done("Hubble research"),
    ])
    outcome = await h.run("Research Hubble")
    assert outcome.ok, outcome.error
    assert sum(p["type"] == "click" for p in h.actuator.payloads) == 3
    assert sum(p.get("combo") == "cmd+ctrl+f" for p in h.actuator.payloads) == 1
    assert h.actuator.payloads[-1]["type"] == "navigate"
    notes = [item.note for call in h.reasoner.calls for item in call["history"]]
    assert any("cycle" in note and "replan" in note for note in notes)
    assert any("No input sent" in note and "cycle" in note for note in notes)
    # A8: both cycle notices are flagged, so repeats render folded in the model's history.
    flagged = [item for call in h.reasoner.calls for item in call["history"]
               if "cycle" in item.note and ("No input sent" in item.note or "replan" in item.note)]
    assert flagged and all(item.notice for item in flagged)
    assert h.prompt.asked  # Recovery must not bypass the navigation approval.


@pytest.mark.asyncio
async def test_recovery_still_stops_a_model_that_insists_on_the_same_cycle():
    h = cycle_harness([
        act("key", combo="cmd+ctrl+f"),
        *[step for _ in range(8) for step in (act("click", element_id=1),
                                            act("key", combo="escape"))],
    ])
    outcome = await h.run()
    assert not outcome.ok
    assert sum(p["type"] == "click" for p in h.actuator.payloads) == 3
    assert "cycle" in outcome.error


@pytest.mark.asyncio
async def test_fullscreen_recovery_cannot_extend_host_step_budget():
    h = cycle_harness([act("key", combo="cmd+ctrl+f"), act("click", element_id=1)],
                      policy=SessionPolicy(settle_ms=0, max_steps=1))
    outcome = await h.run()
    assert not outcome.ok
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_stop_during_cycle_recovery_prevents_any_further_planning_or_input():
    h = cycle_harness([
        act("key", combo="cmd+ctrl+f"),
        *[step for _ in range(5) for step in (act("click", element_id=1),
                                            act("key", combo="escape"))],
    ])
    original_emit = h.ui.emit

    def stop_on_recovery(kind, **fields):
        original_emit(kind, **fields)
        if fields.get("text", "").startswith("Repeated cycle detected"):
            h.session.controls.stop()

    h.ui.emit = stop_on_recovery
    outcome = await h.run()
    assert not outcome.ok
    assert "owner" in outcome.error.lower()
    assert len(h.actuator.payloads) == len(h.reasoner.calls) == 6


@pytest.mark.asyncio
async def test_cycle_recovery_cannot_reset_model_call_budget():
    h = cycle_harness([
        act("key", combo="cmd+ctrl+f"),
        *[step for _ in range(4) for step in (act("click", element_id=1),
                                            act("key", combo="escape"))],
    ], policy=SessionPolicy(settle_ms=0, max_model_calls=6))
    outcome = await h.run()
    assert not outcome.ok
    assert "model-call budget" in outcome.error
    assert len(h.reasoner.calls) == len(h.actuator.payloads) == 6

