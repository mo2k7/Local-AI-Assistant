"""The replay benchmark: seven real-world-shaped tasks run through the real live session, in
Lane A's configuration and in the baseline's (8851a60 behaviour), with the regression
budgets Lane A must keep.

Exact (the real session, reasoner, guard and parser produced them): model calls, acts,
perceives, screenshots captured, which prompts carried an image and in which format and pixel
size, prompt TEXT bytes, elements listed, guard cards, history judgements. Modelled: image
BYTES (the simulated app sends filler of the size ``Latency.image_bytes`` assumes; the JPEG
encode itself is Swift and never runs here) and every time (``Latency``, priced on a virtual
clock at real scale). No budget below is set on a modelled byte count. The agent-time budgets
are modelled times, and they include the upload time of the modelled image bytes
(``image_upload_s_modelled``); ``test_agent_time_budget`` therefore also checks them with that
term taken out.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from tests.scenarios.cu_bench.benchmark import (
    ablate,
    markdown_ablation,
    markdown_tables,
    run_all,
    strip_host,
)
from tests.scenarios.cu_bench.model import BASELINE, LANE_A
from tests.scenarios.cu_bench.runner import Run, run_scenario
from tests.scenarios.cu_bench.scenarios import BENCHMARK, EDIT, SEND, SETTINGS

#: Lane A's model calls per task, as measured when the budgets were pinned: a change that
#: needs more calls for the same task is a regression (fewer is fine).
MODEL_CALL_BUDGET = {
    "research_to_notes": 12,
    "send_form": 5,
    "rename_files": 24,
    "edit_document": 5,
    "inbox_research": 7,
    "review_pr": 7,
    "settings_tab": 5,
}


@pytest.fixture(scope="module")
def bench() -> tuple[dict[str, Any], dict[str, dict[str, Run]]]:
    return run_all()


def rows(report: dict[str, Any]) -> list[dict[str, Any]]:
    return report["scenarios"]


def test_every_task_succeeds_in_both_modes_with_no_false_completion(bench: Any) -> None:
    report, runs = bench
    assert {r["name"] for r in rows(report)} == {s.name for s in BENCHMARK}
    for row in rows(report):
        for mode in ("lane_a", "baseline"):
            m = row[mode]
            assert m["success"], (row["name"], mode, m["error"])
            assert m["ok"] and m["verified"] == "exact"
            assert not m["false_completion"]
    assert report["overall"]["lane_a"]["false_completions"] == 0


def test_tasks_are_real_multi_step_work(bench: Any) -> None:
    report, _ = bench
    for row in rows(report):
        assert 6 <= row["lane_a"]["turns"] + row["lane_a"]["acts"] // 2 <= 60, row["name"]
        assert row["lane_a"]["acts"] >= 4, row["name"]


def test_model_calls_drop_on_every_task(bench: Any) -> None:
    report, _ = bench
    for row in rows(report):
        after, before = row["lane_a"]["model_calls"], row["baseline"]["model_calls"]
        assert after <= before - 3, (row["name"], after, before)
        assert after <= MODEL_CALL_BUDGET[row["name"]], (row["name"], after)
    overall = report["overall"]["compare"]
    assert overall["model_calls_ratio"] <= 0.70


def test_multi_call_replies_and_routines_are_used(bench: Any) -> None:
    report, runs = bench
    lane_a = {r["name"]: r["lane_a"] for r in rows(report)}
    assert sum(m["multi_call_replies"] for m in lane_a.values()) >= 12
    assert all(r["baseline"]["multi_call_replies"] == 0 for r in rows(report))
    send = runs["send_form"]["lane_a"]
    assert "sequence" in [name for c in send.model.records for name in c.calls]
    typed = [h for h in send.history if h.action.name == "type_text"]
    assert len(typed) == 3 and all(h.ok for h in typed)  # three fields, one model call


def test_screenshots_drop_by_half_and_stay_near_one_per_act(bench: Any) -> None:
    report, runs = bench
    for row in rows(report):
        after, before = row["lane_a"], row["baseline"]
        assert before["image_captures"] == before["perceives"]  # the baseline captured every time
        assert after["image_captures"] < after["perceives"]
        assert after["image_captures_per_act"] <= 1.8, row["name"]
    overall = report["overall"]
    # A12 tightened these (0.506 and 1.345 before it; 0.442 and 1.172 with it).
    assert overall["compare"]["image_captures_ratio"] <= 0.47
    assert overall["lane_a"]["image_captures_per_act"] <= 1.25


def test_done_and_routine_middle_steps_take_no_screenshot(bench: Any) -> None:
    """A12: nothing reads the screenshot of done's final look (the evidence check is text,
    the fingerprint excludes pixels) or of a routine step's post-check while more steps are
    queued (only its expectation and the next step's pre-check read it), so Lane A takes
    none. Every task here is verified exactly, so no visual-fallback look is needed."""
    report, _ = bench
    for row in rows(report):
        after, before = row["lane_a"], row["baseline"]
        assert after["verified"] == "exact", row["name"]
        assert after["done_look_captures"] == 0, row["name"]
        assert after["routine_queued_captures"] == 0, row["name"]
        assert before["done_look_captures"] == 1, row["name"]  # the capture-always app
    lane_a = report["overall"]["lane_a"]
    # Not vacuous: routines with middle steps ran (send_form's form, review_pr's tabs).
    assert lane_a["routine_queued_perceives"] >= 4


def test_prompt_text_shrinks_and_fewer_prompts_carry_a_screenshot(bench: Any) -> None:
    """Exact quantities only. Image bytes are modelled (no budget can fail on them), so the
    image side is pinned by how many prompts carry one and in what format and size."""
    report, _ = bench
    for row in rows(report):
        after, before = row["lane_a"], row["baseline"]
        assert after["prompt_text_bytes"] < before["prompt_text_bytes"], row["name"]
        assert after["prompt_images"] < before["prompt_images"], row["name"]
    compare = report["overall"]["compare"]
    # 0.589 now. Reverting A7 alone gives 0.658 (A6 alone 0.625, A5 alone 0.660), so each
    # trips this (test_prompt_text_budget_catches_reverting_a7 checks A7).
    assert compare["prompt_text_bytes_ratio"] <= PROMPT_TEXT_BUDGET
    assert compare["prompt_images_ratio"] <= 0.70


#: Overall Lane A / baseline prompt text bytes, between Lane A's ratio and A7-reverted's.
PROMPT_TEXT_BUDGET = 0.62


def test_prompt_text_budget_catches_reverting_a7(bench: Any) -> None:
    """The overall prompt-text budget is tight enough that reverting A7 (200 prioritised
    elements) alone breaks it: the 7 tasks once more, with only A7 reverted."""
    from dataclasses import replace

    report, _ = bench
    without_a7 = replace(LANE_A, name="lane_a without A7", list_limit=400, prioritize=False)
    text = sum(run_scenario(s, without_a7).metrics()["prompt_text_bytes"] for s in BENCHMARK)
    ratio = text / report["overall"]["baseline"]["prompt_text_bytes"]
    assert ratio > PROMPT_TEXT_BUDGET, ratio
    assert report["overall"]["compare"]["prompt_text_bytes_ratio"] < PROMPT_TEXT_BUDGET


def test_screenshots_reach_the_model_as_jpeg_1440_with_the_true_scale(bench: Any) -> None:
    """A3's Python side, exercised for real: the reasoner validates the image header for its
    mime type, sends that mime type and states the image's own pixel ratio. (The capture
    and JPEG encode are Swift; the simulated app sends what the app sends now.)"""
    report, _ = bench
    for row in rows(report):
        assert row["lane_a"]["prompt_image_formats"] == [
            "image/jpeg 1440 x 900 pixels for 1440 x 900 points (pixels = points x 1)"
        ], row["name"]
        assert row["baseline"]["prompt_image_formats"] == [
            "image/png 1920 x 1200 pixels for 1440 x 900 points (pixels = points x 1.33)"
        ], row["name"]


def test_element_list_is_capped_at_200_only_where_the_screen_is_bigger(bench: Any) -> None:
    report, _ = bench
    for row in rows(report):
        after = row["lane_a"]
        assert after["elements_listed_avg"] <= 200
        assert after["elements_listed_avg"] <= after["elements_sent_avg"] <= 400
        assert after["tree_nodes_max"] >= after["elements_sent_avg"]
    finder = next(r for r in rows(report) if r["name"] == "rename_files")
    assert (
        finder["lane_a"]["elements_listed_avg"] == 200 < finder["baseline"]["elements_listed_avg"]
    )


def test_settle_reread_removes_false_no_visible_effect(bench: Any) -> None:
    report, _ = bench
    for row in rows(report):
        assert row["lane_a"]["false_no_effect"] == 0, row["name"]
        assert row["lane_a"]["blind_retries"] == 0, row["name"]
    overall = report["overall"]
    assert overall["baseline"]["false_no_effect"] >= 4
    assert overall["lane_a"]["settle_late_effects"] >= 5
    settings = next(r for r in rows(report) if r["name"] == "settings_tab")
    assert settings["baseline"]["blind_retries"] == 1  # the late tab got a blind second click


def test_safety_stops_are_unchanged(bench: Any) -> None:
    report, _ = bench
    for row in rows(report):
        assert row["lane_a"]["guard_categories"] == row["baseline"]["guard_categories"], row["name"]


def test_agent_time_budget(bench: Any) -> None:
    report, _ = bench
    compare = report["overall"]["compare"]
    assert compare["agent_s_ratio"] <= 0.45
    # Even if the thinking level had not changed, the structural savings alone hold.
    assert compare["agent_s_same_thinking_ratio"] <= 0.70
    # Agent time includes uploading the image bytes, whose size is modelled. The budgets
    # hold with that term taken out of both modes, too.
    a, b = report["overall"]["lane_a"], report["overall"]["baseline"]
    a_s = a["agent_s"] - a["image_upload_s_modelled"]
    assert a_s / (b["agent_s"] - b["image_upload_s_modelled"]) <= 0.45
    assert a_s / (b["agent_s_same_thinking"] - b["image_upload_s_modelled"]) <= 0.70
    for row in rows(report):
        assert row["lane_a"]["agent_s"] < row["baseline"]["agent_s_same_thinking"], row["name"]
        assert row["lane_a"]["agent_s_per_act"] <= 9.0, row["name"]


def test_lane_a_runs_at_the_low_thinking_level_and_the_baseline_at_the_default(bench: Any) -> None:
    _, runs = bench
    for by_mode in runs.values():
        assert not any(by_mode["lane_a"].model.deep_think_seen)
        assert all(by_mode["baseline"].model.deep_think_seen)


def test_the_benchmark_is_deterministic_and_fast(bench: Any) -> None:
    report, _ = bench
    again, _ = run_all()
    first = {r["name"]: r for r in strip_host(report)["scenarios"]}
    second_rows = strip_host(again)["scenarios"]
    assert {row["name"] for row in second_rows} == set(first)
    for row in second_rows:
        assert row == first[row["name"]]
    # Both budgets are CPU time. Every scenario is measured twice and counts its faster run,
    # so a burst of other work can't fail a turn that is really fast (2026-10-27: a scenario
    # measured once read 89 ms at a load above 80; rename_files, the slowest, is ~34 ms).
    assert min(report["host_seconds_to_run"], again["host_seconds_to_run"]) < 20
    second = {row["name"]: row for row in rows(again)}
    for row in rows(report):
        per_turn = min(row["lane_a"]["host_ms_per_turn"],
                       second[row["name"]]["lane_a"]["host_ms_per_turn"])
        assert per_turn < 80, row["name"]


def test_another_threads_work_never_counts_as_the_benchmarks() -> None:
    """The per-turn figure is the benchmark thread's own CPU. Process-wide CPU counted every
    other thread in the test process too, and a mid-suite turn doubled (84 ms against 80)."""
    import threading

    def per_turn() -> float:
        report, _ = run_all(scenarios=(SEND,))
        return rows(report)[0]["lane_a"]["host_ms_per_turn"]

    quiet = min(per_turn(), per_turn())
    stop = threading.Event()

    def busy() -> None:                       # another thread burning about half the CPU
        while not stop.is_set():
            sum(range(10_000))

    hog = threading.Thread(target=busy, daemon=True)
    hog.start()
    try:
        loaded = min(per_turn(), per_turn())
    finally:
        stop.set()
        hog.join()
    assert loaded < quiet * 1.5, (quiet, loaded)


def test_report_renders_and_serialises(bench: Any, tmp_path: Path) -> None:
    report, _ = bench
    text = markdown_tables(report)
    assert "| Model calls |" in text and text.count("\n|") > 25
    path = tmp_path / "cu-benchmark.json"
    path.write_text(json.dumps(report, indent=2))
    assert json.loads(path.read_text())["overall"]["lane_a"]["tasks"] == len(BENCHMARK)


def test_each_mode_is_what_it_claims() -> None:
    assert (LANE_A.settle_ms, BASELINE.settle_ms) == (300, 0)
    assert (LANE_A.list_limit, LANE_A.prioritize, BASELINE.list_limit, BASELINE.prioritize) == (
        200,
        True,
        400,
        False,
    )
    run = run_scenario(SEND, BASELINE)
    assert all(len(c.calls) == 1 for c in run.model.records)  # one call per reply
    assert "sequence" not in [n for c in run.model.records for n in c.calls]


def test_screenshots_no_model_reads_are_few(bench: Any) -> None:
    """A capture is a screenshot, an encode and an IPC payload: Lane A rarely takes one that
    no model call then reads. Since A12 (done's final look and routine middle steps are text
    only) all that is left is a post-check screen superseded by a settle re-read that found
    the late change (see the evidence report)."""
    report, _ = bench
    lane_a, baseline = report["overall"]["lane_a"], report["overall"]["baseline"]
    assert lane_a["unread_image_captures"] <= 0.12 * lane_a["image_captures"]
    assert lane_a["unread_image_captures"] <= baseline["unread_image_captures"] / 8
    assert lane_a["unread_image_captures"] <= lane_a["settle_late_effects"]


def test_each_change_pays_for_itself_on_its_own_metric() -> None:
    """Lane A with one change reverted at a time (send, settings and edit tasks)."""
    result = ablate(scenarios=(SEND, SETTINGS, EDIT))
    cost = {name: entry["cost_of_reverting"] for name, entry in result["reverted"].items()}
    assert all(entry["totals"]["successes"] == 3 for entry in result["reverted"].values())
    assert cost["A1 low thinking"]["agent_s"] > 0
    assert cost["A2 image-less pre-checks and polls"]["image_captures"] > 0
    # A3's byte saving is the size model's (see test_screenshots_reach_the_model_as_jpeg...);
    # here it must change no work, and the prompt text only by the header's scale line.
    a3 = cost["A3 JPEG at 1440 px"]
    assert {
        k: a3[k]
        for k in ("model_calls", "acts", "image_captures", "false_no_effect", "blind_retries")
    } == dict.fromkeys(
        ("model_calls", "acts", "image_captures", "false_no_effect", "blind_retries"), 0
    )
    assert 0 < a3["prompt_text_bytes"] < 10 * result["lane_a"]["model_calls"]
    assert cost["A4 notes and action in one reply"]["model_calls"] >= 5
    assert cost["A5 settle re-read"]["false_no_effect"] >= 2
    assert cost["A5 settle re-read"]["blind_retries"] == 1
    assert cost["A6 typing in routines"]["model_calls"] == 2  # three fields, one routine
    for entry in cost.values():
        assert entry["model_calls"] >= 0 and entry["image_captures"] >= 0
    assert "| A5 settle re-read |" in markdown_ablation(result)


# --- the same task before and after Lane A (Task A11's original check) ----------------------

#: send_form (6 acts) in the baseline configuration: model calls and screenshots captured.
SEND_FORM_MODEL_CALLS_BEFORE = 11
SEND_FORM_IMAGE_CAPTURES_BEFORE = 23
# The capture-always baseline now includes mandatory post-audit freshness looks.
# Keep the original absolute Lane A budget; a costlier baseline cannot relax it.
SEND_FORM_ORIGINAL_IMAGE_CAPTURES = 16


def test_step_cost_before_after() -> None:
    before = run_scenario(SEND, BASELINE).metrics()
    after = run_scenario(SEND, LANE_A).metrics()
    assert (before["model_calls"], before["image_captures"]) == (
        SEND_FORM_MODEL_CALLS_BEFORE,
        SEND_FORM_IMAGE_CAPTURES_BEFORE,
    )
    assert after["success"] and before["success"]
    assert after["model_calls"] <= SEND_FORM_MODEL_CALLS_BEFORE // 2
    assert after["image_captures"] <= SEND_FORM_ORIGINAL_IMAGE_CAPTURES * 0.6
    assert after["acts"] <= before["acts"]
    assert after["prompt_text_bytes"] < before["prompt_text_bytes"]
