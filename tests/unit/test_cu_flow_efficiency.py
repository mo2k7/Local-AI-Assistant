"""Deterministic work counts, not claims about live provider latency."""

import asyncio
from copy import deepcopy

import pytest

from agent_host.computer_use.document_actions import DocumentRead
from agent_host.computer_use.ports import ActResult
from agent_host.computer_use.reasoner import build_contents
from tests.unit.cu_live_fakes import Harness, act, done, el, notes, screen
from tests.unit.test_cu_checkpoints import attach
from tests.unit.test_cu_long_task_features import routine


class CountingStore:
    def __init__(self):
        self.writes = []

    def save(self, key, data):
        self.writes.append(deepcopy(data))


def read_result():
    return ActResult(True, "", "ax", {}, None,
                     document=DocumentRead("Document", 0, 8, 8, "a" * 64, True))


@pytest.mark.asyncio
async def test_bounded_read_avoids_redundant_capture_and_checkpoint_writes():
    h = Harness([act("read_text", element_id=7), done("Document")],
                [notes("Document")], results=[read_result()])
    store = CountingStore()
    attach(h, store)
    assert (await h.run()).ok
    # Initial screen, fresh target precheck, fresh final verification.
    assert h.screen.count == 3
    assert len(store.writes) == 1
    assert store.writes[0]["in_flight"] is False
    metrics = h.audits[-1]
    assert metrics["perception_calls"] == 3
    assert metrics["reused_read_screens"] == 1
    assert metrics["checkpoint_writes"] == 1
    assert metrics["perception_seconds"] >= 0 and metrics["action_seconds"] >= 0


@pytest.mark.asyncio
async def test_owner_control_during_read_forces_new_observation():
    h = Harness([act("read_text", element_id=7), done("OWNER NOTE")],
                [notes("Document"), notes("Document"), notes("OWNER NOTE")],
                results=[read_result()])
    h.actuator.gate = asyncio.Event()
    run = asyncio.create_task(h.run())
    await h.actuator.started.wait()
    h.session.controls.pause()
    h.session.controls.resume()
    h.actuator.gate.set()
    assert (await run).ok
    assert h.reasoner.calls[1]["state"].elements[0].value == "OWNER NOTE"
    assert h.audits[-1]["reused_read_screens"] == 0


@pytest.mark.asyncio
async def test_mutations_still_checkpoint_before_dispatch_and_after_outcome():
    h = Harness([act("scroll", element_id=7, direction="down"), done("Document")],
                [notes("Document")])
    store = CountingStore()
    attach(h, store)
    assert (await h.run()).ok
    assert [w["in_flight"] for w in store.writes] == [False, True, False]
    assert h.screen.count == 4


@pytest.mark.asyncio
async def test_routine_does_not_claim_another_model_call_for_each_step():
    h = Harness([act("sequence", steps=routine()), done("Document")], [notes("Document")])
    assert (await h.run()).ok
    planning = [e for e in h.ui.of("step") if e.get("status") == "planning"]
    assert len(planning) == len(h.reasoner.calls) == 2
    assert len(h.actuator.payloads) == 2


# --- A2: only a perceive whose screenshot is read asks for one ----------------------------
#
# The pre-action check reads the fresh elements, app, window title, host and verdict, and
# `observe` polls read an expectation over the elements: neither reads pixels. The model
# plans on, and `done` verifies against, a full perceive.

#: Image captures of the four-chunk read scenario below before A2, measured by running it
#: on the unchanged session: the initial screen, one pre-check per chunk (4), and the final
#: verification. Every perceive then captured and encoded a screenshot.
FOUR_CHUNK_READ_IMAGE_CAPTURES_BEFORE = 6


def four_chunk_read() -> Harness:
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    results = [
        ActResult(
            True, "", "ax", {}, None,
            document=DocumentRead("x" * 4000, i * 4000, (i + 1) * 4000, 16000, "a" * 64, i == 3),
        )
        for i in range(4)
    ]
    return Harness(
        [*(act("read_text", element_id=1, offset=i * 4000) for i in range(4)), done("Document")],
        [state],
        results=results,
    )


@pytest.mark.asyncio
async def test_precheck_requests_no_image():
    planned = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)))
    changed = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Edited")
    h = Harness([act("click", element_id=6), done()], [planned, planned, changed])
    assert (await h.run()).ok
    # initial plan screen, pre-check, post-act check, final verification
    assert h.screen.want_image == [True, False, True, True]
    assert len(h.actuator.payloads) == 1


@pytest.mark.asyncio
async def test_imageless_precheck_still_compares_window_title_exactly():
    planned = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Untitled")
    renamed = screen(el(6, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0)), title="Untitled 2")
    h = Harness([act("click", element_id=6), done()], [planned, renamed])
    assert (await h.run()).ok
    assert h.actuator.payloads == []  # same app and element, but another window: never acted
    assert "changed" in h.history(1)[0].note


@pytest.mark.asyncio
async def test_observe_polls_request_no_image_final_has_image():
    loading = screen(el(1, "AXStaticText", "Loading"))
    ready = screen(el(1, "AXStaticText", "Ready"))
    h = Harness(
        [act("observe", expect={"text": "Ready"}, timeout_ms=2000), done("Ready")],
        [loading, loading, ready],
    )
    assert (await h.run()).ok
    # plan screen, two polls (the second one meets the expectation), the screen the model
    # plans on, then the final verification: only the polls skip the capture.
    assert h.screen.want_image == [True, False, False, True, True]
    planned_on = h.reasoner.calls[1]["state"]
    assert planned_on.screenshot_png_b64  # a real screenshot, not the poll's empty one
    assert planned_on.elements[0].label == "Ready"
    assert h.history(1)[0].ok


@pytest.mark.asyncio
async def test_observe_timeout_also_ends_on_a_full_perceive():
    loading = screen(el(1, "AXStaticText", "Loading"))
    h = Harness(
        [act("observe", expect={"text": "Ready"}, timeout_ms=300), done("Loading")], [loading]
    )
    assert (await h.run()).ok
    assert not h.history(1)[0].ok
    polls = h.screen.want_image[1:-2]
    assert polls and not any(polls)
    assert h.screen.want_image[-2:] == [True, True]  # model's screen, then the final check
    assert h.reasoner.calls[1]["state"].screenshot_png_b64


@pytest.mark.asyncio
async def test_failed_precheck_takes_one_full_perceive_before_replan():
    planned = screen(el(6, "AXButton", "Bold", (1060.0, 160.0, 48.0, 24.0)))
    moved = screen(el(6, "AXButton", "Bold", (1060.0, 220.0, 48.0, 24.0)))  # 60 pt lower
    h = Harness([act("click", element_id=6), done()], [planned, moved])
    assert (await h.run()).ok
    assert h.actuator.payloads == []
    # plan screen; the pre-check and its confirming re-perceive (no image); then exactly
    # one full perceive, which the model re-plans on; then the final verification.
    assert h.screen.want_image == [True, False, False, True, True]
    replanned_on = h.reasoner.calls[1]["state"]
    assert replanned_on.screenshot_png_b64
    assert replanned_on.elements[0].frame == (1060.0, 220.0, 48.0, 24.0)


@pytest.mark.asyncio
async def test_image_capture_count_drops():
    h = four_chunk_read()
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 4
    # The pre-check still looks again before every act ...
    assert h.screen.count == FOUR_CHUNK_READ_IMAGE_CAPTURES_BEFORE
    # ... but only the plan screen and the final verification capture a screenshot.
    assert h.screen.image_captures <= FOUR_CHUNK_READ_IMAGE_CAPTURES_BEFORE - 2
    assert h.audits[-1]["reused_read_screens"] == 4


def prompt_text(h: Harness, call: int) -> tuple[str, bool]:
    """The text of the user turn the model got on planning call ``call``, and whether it
    carried an image part."""
    c = h.reasoner.calls[call]
    parts = build_contents(c["task"], c["state"], c["history"], c["steering"])[0]["parts"]
    return "\n".join(p.get("text", "") for p in parts), any("inline_data" in p for p in parts)


@pytest.mark.asyncio
async def test_read_scenario_later_turns_say_text_only_not_privacy():
    h = four_chunk_read()
    assert (await h.run()).ok
    assert len(h.reasoner.calls) == 5  # four reads, then done
    first, has_image = prompt_text(h, 0)
    assert has_image and "No screenshot" not in first and "No new screenshot" not in first
    for call in range(1, 5):
        assert h.reasoner.calls[call]["state"].image_omitted
        text, has_image = prompt_text(h, call)
        assert not has_image
        assert "No new screenshot this turn: the screen was re-read as text only" in text
        assert "privacy" not in text.lower()


@pytest.mark.asyncio
async def test_screens_the_model_replans_on_after_a_refusal_or_observe_have_images():
    planned = screen(el(6, "AXButton", "Bold", (1060.0, 160.0, 48.0, 24.0)))
    moved = screen(el(6, "AXButton", "Bold", (1060.0, 220.0, 48.0, 24.0)))
    h = Harness([act("click", element_id=6), done()], [planned, moved])
    assert (await h.run()).ok
    assert not h.reasoner.calls[1]["state"].image_omitted
    assert prompt_text(h, 1)[1]  # an image part: the full perceive after the refusal


# --- A11: the same task before and after Lane A ------------------------------------------
#
# The replay benchmark (tests/scenarios/) runs real-world-shaped tasks through the real
# session, reasoner, guard and parser. This pins the step cost of one of them, the 6-act
# "fill in and send an email" task, against the numbers its baseline configuration
# (8851a60 behaviour) produced when they were recorded.

#: send_form in the baseline configuration: model calls and screenshots captured.
SEND_FORM_MODEL_CALLS_BEFORE = 11
SEND_FORM_IMAGE_CAPTURES_BEFORE = 16


def test_step_cost_before_after():
    from tests.scenarios.cu_bench.model import BASELINE, LANE_A
    from tests.scenarios.cu_bench.runner import run_scenario
    from tests.scenarios.cu_bench.scenarios import SEND

    before = run_scenario(SEND, BASELINE).metrics()
    after = run_scenario(SEND, LANE_A).metrics()
    assert (before["model_calls"], before["image_captures"]) == (
        SEND_FORM_MODEL_CALLS_BEFORE, SEND_FORM_IMAGE_CAPTURES_BEFORE)
    assert after["success"] and before["success"]
    assert after["model_calls"] <= SEND_FORM_MODEL_CALLS_BEFORE // 2
    assert after["image_captures"] <= SEND_FORM_IMAGE_CAPTURES_BEFORE * 0.6
    assert after["acts"] <= before["acts"]
    assert after["prompt_bytes_per_call"] < before["prompt_bytes_per_call"] / 4
