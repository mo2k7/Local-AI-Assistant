"""Deterministic work counts, not claims about live provider latency."""

import asyncio
from copy import deepcopy
from dataclasses import replace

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
    assert h.screen.count == 4
    assert len(store.writes) == 1
    assert store.writes[0]["in_flight"] is False
    metrics = h.audits[-1]
    assert metrics["perception_calls"] == 4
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
    assert h.screen.count == 5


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
# plans on a full perceive; `done`'s final look is text only (A12, below).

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
    # initial plan screen, pre-check, post-act check, final verification (text only, A12)
    assert h.screen.want_image == [True, False, False, True, False]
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
    # plans on, then the final verification: only the polls and the final exact check (A12)
    # skip the capture.
    assert h.screen.want_image == [True, False, False, True, False]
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
    assert h.screen.want_image[-2:] == [True, False]  # model's screen, then the final check
    assert h.reasoner.calls[1]["state"].screenshot_png_b64


@pytest.mark.asyncio
async def test_failed_precheck_takes_one_full_perceive_before_replan():
    planned = screen(el(6, "AXButton", "Bold", (1060.0, 160.0, 48.0, 24.0)))
    moved = screen(el(6, "AXButton", "Bold", (1060.0, 220.0, 48.0, 24.0)))  # 60 pt lower
    h = Harness([act("click", element_id=6), done()], [planned, moved])
    assert (await h.run()).ok
    assert h.actuator.payloads == []
    # plan screen; the pre-check and its confirming re-perceive (no image); then exactly
    # one full perceive, which the model re-plans on; then the final verification (text).
    assert h.screen.want_image == [True, False, False, True, False]
    replanned_on = h.reasoner.calls[1]["state"]
    assert replanned_on.screenshot_png_b64
    assert replanned_on.elements[0].frame == (1060.0, 220.0, 48.0, 24.0)


@pytest.mark.asyncio
async def test_image_capture_count_drops():
    h = four_chunk_read()
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 4
    # The pre-check still looks again before every act ...
    assert h.screen.count == FOUR_CHUNK_READ_IMAGE_CAPTURES_BEFORE + 4  # audit rechecks
    # ... but only the plan screen captures a screenshot (the final check is text only).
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


def _read_then(*steps, decisions: list[str] | None = None) -> Harness:
    """A read_text whose continuation screen is reused (image-less), then ``steps``."""
    state = screen(el(1, "AXTextArea", "Text", value="Document"))
    return Harness(
        [act("read_text", element_id=1), *steps],
        [state],
        results=[ActResult(True, "", "ax", {}, None,
                           document=DocumentRead("Document", 0, 8, 8, "a" * 64, True))],
        decisions=decisions,
    )


@pytest.mark.asyncio
async def test_xy_reply_on_the_reused_read_screen_replans_on_a_full_perceive():
    # Final review I1 (A2 x A8): an x/y reply planned on the image-less read screen is
    # refused, and the model must then see an image, not the same text-only screen again
    # (three such refusals in a row used to end the session).
    click = act("click", x=600, y=400, why_coordinates="saw it")
    # A bare point is an "unknown" guard card: the owner allows each click once.
    h = _read_then(click, click, click, done("Document"), decisions=["once", "once"])
    outcome = await h.run()
    assert outcome.ok, outcome.error
    assert h.reasoner.calls[1]["state"].image_omitted  # the reused read screen
    assert "No screenshot this turn" in h.history(2)[-1].note
    replanned_on = h.reasoner.calls[2]["state"]
    assert replanned_on.screenshot_png_b64 and not replanned_on.image_omitted
    assert prompt_text(h, 2)[1]
    assert len(h.actuator.payloads) == 3  # the read, then both clicks planned on images


@pytest.mark.asyncio
async def test_reasoner_timeout_on_the_reused_read_screen_replans_on_a_full_perceive():
    async def slow(state):
        await asyncio.sleep(5)

    h = _read_then(slow, done("Document"))
    h.session._policy = replace(h.session._policy, reasoner_timeout_s=0.05)
    outcome = await h.run()
    assert outcome.ok, outcome.error
    assert h.reasoner.calls[1]["state"].image_omitted
    replanned_on = h.reasoner.calls[2]["state"]
    assert replanned_on.screenshot_png_b64 and not replanned_on.image_omitted


@pytest.mark.asyncio
async def test_read_screen_gate_is_one_shot():
    # Final review M5: the reused read screen is plannable only until the next perceive.
    h = _read_then(done("Document"))
    seen = []
    original = h.session._perceive

    async def spy(**kwargs):
        state = await original(**kwargs)
        seen.append(h.session._read_screen)
        return state

    h.session._perceive = spy
    assert (await h.run()).ok
    assert h.session._read_screen is None
    assert all(gate is None for gate in seen)  # every perceive cleared it


@pytest.mark.asyncio
async def test_done_planned_on_the_image_less_read_screen_cannot_pass_visual():
    # Final review M1: "visual" means the model saw the screen it says shows the result.
    # A done planned on the image-less read screen is refused with an observe-first hint
    # (not a session failure); the next turn plans on a full perceive and may pass it.
    h = _read_then(done("never on any screen"), done("never on any screen"))
    outcome = await h.run()
    assert (outcome.ok, outcome.verified) == (True, "visual"), outcome.error
    assert len(h.reasoner.calls) == 3
    refused = h.history(2)[-1]
    assert refused.action.name == "done" and not refused.ok
    assert "observe" in refused.note and "screenshot" in refused.note
    planned_on = h.reasoner.calls[2]["state"]
    assert planned_on.screenshot_png_b64 and not planned_on.image_omitted
    assert [r["verified"] for r in h.audits if r["type"] == "computer_done"] == ["visual"]


@pytest.mark.asyncio
async def test_done_planned_on_a_withheld_screenshot_cannot_pass_visual():
    # The app withheld the planned screen's image (C15): the model saw no pixels, so the
    # visual fallback never applies, even if the final full look has a screenshot.
    blind = replace(notes("same"), screenshot_png_b64="")
    h = Harness([done("never on any screen")], [blind, blind, notes("same")])
    outcome = await h.run()
    assert not outcome.ok and outcome.verified == "none"
    assert "evidence was not verified" in outcome.error
    assert not any(r["type"] == "computer_done" for r in h.audits)
    assert h.screen.want_image == [True, False]  # no full look for a fallback that can't pass


# --- A12: no screenshot that nothing reads ----------------------------------------------
#
# done's evidence check reads element labels/values, the window title and the URL, and the
# "visual" fallback compares fingerprints (which exclude pixels). Only that fallback asks
# whether the final screen carries an image at all, so only it takes a full perceive.


def _computer_done(h: Harness) -> dict:
    return next(r for r in h.audits if r["type"] == "computer_done")


@pytest.mark.asyncio
async def test_done_verification_takes_no_screenshot():
    h = Harness([done("Document")], [notes("Document")])
    outcome = await h.run()
    assert outcome.ok and outcome.verified == "exact"
    # The plan screen (the model reads its image), then the final check: text only.
    assert h.screen.want_image == [True, False]
    record = _computer_done(h)
    assert record["verified"] == "exact"
    assert record["screen"] == notes("Document").fingerprint()  # pixels never in it


def _visual_same_screen() -> Harness:
    from tests.unit.test_cu_live_session import _PLAN_ONE, turn

    return Harness(
        [turn([_PLAN_ONE], None),
         turn([("complete_step", {"step_id": "step-1", "evidence": "Text"})],
              ("done", {"summary": "Finished", "evidence": "never on any screen"}))],
        [notes("same")],
    )


def _canvas() -> Harness:
    canvas = screen(app="Figma", bundle="com.figma.Desktop", tier="canvas")
    return Harness(
        [act("click", x=600, y=400, why_coordinates="canvas app"), done("The shape is blue")],
        [canvas], decisions=["once"],
    )


def _not_seen_screen_changed() -> Harness:
    return Harness([done("Message delivered")], [notes("draft"), notes("sent")])


def _visual_but_final_image_withheld() -> Harness:
    # Same screen, but the app withholds the final screenshot (C15: no permission, or
    # redaction failed closed): the visual fallback has always refused that.
    return Harness([done("never on any screen")],
                   [notes("same"), replace(notes("same"), screenshot_png_b64="")])


def _partial() -> Harness:
    from tests.unit.test_cu_live_session import turn

    return Harness(
        [turn([("set_plan", {"steps": ["One", "Two"]})], None), done("x"), done("x"), done("x")],
        [notes("x")],
    )


@pytest.mark.asyncio
@pytest.mark.parametrize(("build", "ok", "verified", "looks"), [
    # exact: the plan screen, then one text-only final look and nothing else.
    (lambda: Harness([done("Document")], [notes("Document")]), True, "exact", [True, False]),
    # visual: the text look matches the planned screen, so one full look confirms it.
    # (plan screen, the complete_step note's text-only look, then the two final looks)
    (_visual_same_screen, True, "visual", [True, False, False, True]),
    # (plan screen, click pre-check, click post-check, then the two final looks)
    (_canvas, True, "visual", [True, False, False, True, False, True]),
    # none: evidence not on the screen, which also differs from the planned one; no capture.
    (_not_seen_screen_changed, False, "none", [True, False]),
    (_visual_but_final_image_withheld, False, "none", [True, False, True]),
])
async def test_done_outcomes_unchanged_without_the_final_screenshot(build, ok, verified, looks):
    h = build()
    outcome = await h.run()
    assert (outcome.ok, outcome.verified) == (ok, verified), outcome.error
    assert h.screen.want_image == looks
    if ok:
        assert _computer_done(h)["verified"] == verified
    else:
        assert "evidence was not verified" in outcome.error
        assert not any(r["type"] == "computer_done" for r in h.audits)


@pytest.mark.asyncio
async def test_partial_done_takes_no_final_look():
    h = _partial()
    outcome = await h.run()
    assert (outcome.ok, outcome.verified) == (False, "partial")
    assert h.screen.want_image == [True]  # refused before any final look, as before


# A `sequence` routine runs its queued steps without a model call: a middle step's
# post-check is read only against that step's expectation (and the next step's own fresh
# pre-check), never planned on, so it needs no screenshot. Whenever the model plans next
# (the queue ended, or something discarded it) it plans on a full perceive.


def _scrolls(n: int, *, first_expect: dict | None = None) -> list[dict]:
    steps = [
        {
            "action": "scroll",
            "args": {"selector": {"bundle": "com.apple.TextEdit", "window": "Untitled",
                                  "role": "AXTextArea", "label": "Text"},
                     "direction": "down"},
            "expect": {"bundle": "com.apple.TextEdit", "label": "Text"},
        }
        for _ in range(n)
    ]
    if first_expect is not None:
        steps[0]["expect"] = first_expect
    return steps


def _numbered(states: list) -> list:
    """Give each scripted screen its own perceive_id (1, 2, ...)."""
    return [replace(s, perceive_id=i) for i, s in enumerate(states, start=1)]


@pytest.mark.asyncio
async def test_routine_middle_steps_take_no_screenshot():
    h = Harness([act("sequence", steps=_scrolls(3)), done("Document")], [notes("Document")])
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 3 and len(h.reasoner.calls) == 2
    assert h.screen.want_image == [
        True,          # the screen the model planned the routine on
        False, False, False,  # step 1: pre-check, audit recheck, post-check
        False, False, False,  # step 2: pre-check, audit recheck, post-check
        False, False, True,   # step 3: pre-check, audit recheck, full post-check
        False,         # done's final look (text only)
    ]


@pytest.mark.asyncio
async def test_routine_end_planning_state_has_image():
    h = Harness([act("sequence", steps=_scrolls(2)), done("Document")], [notes("Document")])
    assert (await h.run()).ok
    planned_on = h.reasoner.calls[1]["state"]
    assert planned_on.screenshot_png_b64 and not planned_on.image_omitted
    text, has_image = prompt_text(h, 1)
    assert has_image and "No new screenshot" not in text
    # No extra look: the last step's own post-check is the full perceive.
    assert h.screen.want_image == [True, False, False, False, False, False, True, False]


def _routine_click(label: str) -> dict:
    return {"action": "click",
            "args": {"selector": {"bundle": "com.apple.TextEdit", "window": "Untitled",
                                  "role": "AXButton", "label": label}},
            "expect": {"label": label}}


_BOLD = el(4, "AXButton", "Bold", (500.0, 160.0, 48.0, 24.0))


@pytest.mark.asyncio
@pytest.mark.parametrize(("why", "build", "acts"), [
    # step 1's expectation is not met: the queue is dropped after its post-check
    ("unmet expectation",
     lambda: Harness([act("sequence", steps=_scrolls(3, first_expect={"text": "absent"})),
                      done("Document")], [notes("Document")]), 1),
    # step 1 leaves another window in front: step 2 is refused before any act
    ("window changed",
     lambda: Harness([act("sequence", steps=_scrolls(3)), done("Document")],
                     [notes("Document"), notes("Document"),
                      screen(el(7, "AXTextArea", "Text", (320.0, 200.0, 800.0, 520.0),
                                value="Document"), title="Other")]), 1),
    # step 1's click shows no effect: a failed step drops the queue
    ("no visible effect",
     lambda: Harness([act("sequence", steps=[_routine_click("Bold")] * 3), done("Bold")],
                     [screen(_BOLD)]), 1),
])
async def test_discarded_routine_replans_on_full_screen(why, build, acts):
    h = build()
    assert (await h.run()).ok, why
    assert len(h.actuator.payloads) == acts
    assert len(h.reasoner.calls) == 2
    replanned_on = h.reasoner.calls[1]["state"]
    assert replanned_on.screenshot_png_b64 and not replanned_on.image_omitted, why
    assert prompt_text(h, 1)[1], why  # the model's prompt carries the image
    # step 1's post-check was text only (more steps were queued), then ONE full look.
    assert h.screen.want_image == [True, False, False, False, True, False], why


@pytest.mark.asyncio
async def test_routine_step_precheck_still_fresh_and_exact_title():
    text = el(7, "AXTextArea", "Text", (320.0, 200.0, 800.0, 520.0), value="Document")
    retitled = screen(text, title="Untitled ")  # one trailing space: another window title
    states = _numbered([notes("Document"), notes("Document"), notes("Document"),
                        retitled, retitled, retitled])
    h = Harness([act("sequence", steps=_scrolls(3)), done("Document")], states)
    assert (await h.run()).ok
    # Step 1 acted on its own fresh pre-check (perceive 2). Step 2's surface check passed on
    # step 1's post-check (perceive 3), but both of its fresh pre-check looks (4, 5) show
    # another window title, so it never acted; the rest of the queue was dropped.
    assert len(h.actuator.payloads) == 1
    assert h.actuator.perceive_ids == [2]
    assert h.screen.want_image == [
        True,          # plan
        False, False, False,  # step 1: pre-check, audit recheck, post-check
        False, False,  # step 2: pre-check and its confirming re-look, both text only
        True,          # the refusal's one full perceive, which the model re-plans on
        False,         # done's final look
    ]
    refused, stopped = h.history(1)[-2:]
    assert not refused.ok and "changed" in refused.note and "nothing was done" in refused.note
    assert stopped.note.startswith("Routine stopped")
    assert h.reasoner.calls[1]["state"].window_title == "Untitled "
    assert h.reasoner.calls[1]["state"].screenshot_png_b64


@pytest.mark.asyncio
async def test_routine_middle_step_settle_late_effect_stays_text_only():
    from agent_host.computer_use.types import SessionPolicy

    before = screen(_BOLD)
    late = screen(_BOLD, el(5, "AXStaticText", "Bold is on", (500.0, 200.0, 80.0, 20.0)))
    h = Harness(
        [act("sequence", steps=[_routine_click("Bold")] * 2), done("Bold")],
        [before, before, before, late],
        policy=SessionPolicy(perceive_timeout_s=0.5, settle_ms=20),
    )
    assert (await h.run()).ok
    assert len(h.actuator.payloads) == 2
    assert h.screen.want_image == [
        True,                # plan
        False, False, False, False,  # pre-check, audit recheck, post-check, settle read:
                              # more is queued, so no full look of the late screen
        False, False, True, False,  # step 2: pre-check, audit recheck, post, settle
        False,               # done's final look
    ]
    assert h.history(1)[0].ok  # step 1's late effect counted (no false "no visible effect")
