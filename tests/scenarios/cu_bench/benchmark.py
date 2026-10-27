"""Run every scenario in both modes and compare: the numbers behind the evidence report."""

from __future__ import annotations

import time
from collections.abc import Sequence
from typing import Any

from tests.scenarios.cu_bench.model import (
    BASELINE,
    BASELINE_GAPS,
    FIXED_PROMPT_BYTES,
    LANE_A,
    Latency,
    Mode,
)
from tests.scenarios.cu_bench.runner import Run, Scenario, run_scenario
from tests.scenarios.cu_bench.scenarios import BENCHMARK

#: Summed over all scenarios in the overall table.
SUMMED = (
    "turns",
    "acts",
    "model_calls",
    "perceives",
    "image_captures",
    "unread_image_captures",
    "done_look_captures",
    "routine_queued_perceives",
    "routine_queued_captures",
    "captured_image_bytes_modelled",
    "prompt_text_bytes",
    "prompt_images",
    "prompt_image_bytes_modelled",
    "settle_reads",
    "settle_late_effects",
    "judged_no_effect",
    "false_no_effect",
    "blind_retries",
    "guard_cards",
    "invalid_replies",
    "wall_s",
    "agent_s",
    "agent_s_same_thinking",
    "owner_wait_s",
    "model_s",
    "image_upload_s_modelled",
    "thinking_extra_s",
    "perceive_s",
    "act_s",
    "settle_wait_s",
)
#: Real (host) timings: informative, but not deterministic, so never compared or pinned.
HOST_FIELDS = ("host_ms_per_turn",)


def _ratio(after: float, before: float) -> float | None:
    return round(after / before, 3) if before else None


def compare(after: dict[str, Any], before: dict[str, Any]) -> dict[str, Any]:
    keys = (
        "model_calls",
        "image_captures",
        "prompt_text_bytes",
        "prompt_text_bytes_per_call",
        "prompt_images",
        "prompt_image_bytes_modelled",
        "elements_listed_avg",
        "agent_s",
        "agent_s_same_thinking",
        "agent_s_per_act",
        "wall_s",
        "acts",
        "perceives",
    )
    out: dict[str, Any] = {
        f"{k}_ratio": _ratio(after[k], before[k]) for k in keys if k in after and k in before
    }
    out["model_calls_saved"] = before["model_calls"] - after["model_calls"]
    out["image_captures_saved"] = before["image_captures"] - after["image_captures"]
    out["false_no_effect_avoided"] = before["false_no_effect"] - after["false_no_effect"]
    return out


def run_all(
    scenarios: Sequence[Scenario] = BENCHMARK,
    modes: tuple[Mode, Mode] = (LANE_A, BASELINE),
    latency: Latency | None = None,
) -> tuple[dict[str, Any], dict[str, dict[str, Run]]]:
    latency = latency or Latency()
    # CPU seconds of this thread, like host_ms_per_turn: the benchmark runs its event loop here,
    # so its own cost counts and neither a loaded machine's scheduler waits nor other threads in
    # the test process do (process-wide CPU doubled a turn mid-suite). Only the session's small
    # offloaded checkpoint writes aren't counted.
    started = time.thread_time()
    runs: dict[str, dict[str, Run]] = {}
    rows = []
    after_mode, before_mode = modes
    for scenario in scenarios:
        runs[scenario.name] = {mode.name: run_scenario(scenario, mode, latency) for mode in modes}
        after = runs[scenario.name][after_mode.name].metrics()
        before = runs[scenario.name][before_mode.name].metrics()
        rows.append(
            {
                "name": scenario.name,
                "title": scenario.title,
                "task": scenario.task,
                after_mode.name: after,
                before_mode.name: before,
                "compare": compare(after, before),
            }
        )
    overall: dict[str, Any] = {}
    for mode in modes:
        metrics = [row[mode.name] for row in rows]
        total = {k: round(sum(m[k] for m in metrics), 2) for k in SUMMED}
        total["tasks"] = len(metrics)
        total["successes"] = sum(1 for m in metrics if m["success"])
        total["false_completions"] = sum(1 for m in metrics if m["false_completion"])
        total["image_captures_per_act"] = round(total["image_captures"] / max(1, total["acts"]), 3)
        total["prompt_text_bytes_per_call"] = round(
            total["prompt_text_bytes"] / max(1, total["model_calls"])
        )
        total["agent_s_per_act"] = round(total["agent_s"] / max(1, total["acts"]), 2)
        overall[mode.name] = total
    overall["compare"] = compare(overall[after_mode.name], overall[before_mode.name])
    report = {
        "benchmark": "computer-use replay benchmark (Tasks A11 and A12)",
        "deterministic": True,
        "host_seconds_to_run": round(time.thread_time() - started, 2),
        "latency_model": latency.describe(),
        "fixed_prompt_bytes_per_call": FIXED_PROMPT_BYTES,
        "modes": {mode.name: mode.describe() for mode in modes},
        "baseline_gaps": list(BASELINE_GAPS),
        "scenarios": rows,
        "overall": overall,
    }
    return report, runs


def strip_host(report: dict[str, Any]) -> dict[str, Any]:
    """The report without real-time measurements (what must be identical run to run)."""

    def clean(value: Any) -> Any:
        if isinstance(value, dict):
            return {
                k: clean(v)
                for k, v in value.items()
                if k not in HOST_FIELDS and k != "host_seconds_to_run"
            }
        if isinstance(value, list):
            return [clean(v) for v in value]
        return value

    return clean(report)


# --- markdown -------------------------------------------------------------------------------


def _fmt(value: Any) -> str:
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        return f"{value:,.2f}".rstrip("0").rstrip(".") if value % 1 else f"{value:,.0f}"
    if isinstance(value, int):
        return f"{value:,}"
    return str(value)


def _kb(value: float) -> str:
    return f"{value / 1024:,.0f} KB"


def _pct(after: float, before: float) -> str:
    if not before:
        return "n/a"
    return f"{100 * (after - before) / before:+.0f}%"


def markdown_tables(report: dict[str, Any]) -> str:
    a, b = "lane_a", "baseline"
    lines: list[str] = []
    o = report["overall"]
    lines += [
        "### Overall (7 tasks, summed)",
        "",
        "| Metric | Baseline (8851a60 behaviour) | Lane A | Change |",
        "|---|---:|---:|---:|",
    ]
    rows = (
        ("Tasks succeeded (ground truth)", "successes", _fmt),
        ("False completions", "false_completions", _fmt),
        ("Model calls", "model_calls", _fmt),
        ("Acts sent to the app", "acts", _fmt),
        ("Perceives", "perceives", _fmt),
        ("Screenshots captured", "image_captures", _fmt),
        ("Screenshots per act", "image_captures_per_act", _fmt),
        ("Screenshots no model call read", "unread_image_captures", _fmt),
        ("... of them, done's final look", "done_look_captures", _fmt),
        ("... of them, routine steps with more queued", "routine_queued_captures", _fmt),
        ("Prompt text bytes, all calls (exact)", "prompt_text_bytes", _kb),
        ("Prompt text bytes per model call (exact)", "prompt_text_bytes_per_call", _kb),
        ("Prompts carrying a screenshot (exact)", "prompt_images", _fmt),
        ("Prompt image bytes, all calls (modelled)", "prompt_image_bytes_modelled", _kb),
        ('False "no visible effect" judgements', "false_no_effect", _fmt),
        ("Blind radio-tab retries", "blind_retries", _fmt),
        ("Guard cards shown", "guard_cards", _fmt),
        ("Agent time, s (excl. owner waits)", "agent_s", _fmt),
        ("Agent time, s, same thinking level both modes", "agent_s_same_thinking", _fmt),
        ("Agent time per act, s", "agent_s_per_act", _fmt),
    )
    for label, key, fmt in rows:
        before, after = o[b][key], o[a][key]
        change = (
            _pct(after, before)
            if isinstance(before, (int, float)) and key not in ("successes", "false_completions")
            else ""
        )
        lines.append(f"| {label} | {fmt(before)} | {fmt(after)} | {change} |")
    lines += [
        "",
        "Where the agent time goes (seconds, summed over the 7 tasks):",
        "",
        "| Component | Baseline | Lane A |",
        "|---|---:|---:|",
    ]
    for label, key in (
        ("Model calls (upload + prefill + thinking)", "model_s"),
        ("... of which the default-thinking surcharge", "thinking_extra_s"),
        ("... of which uploading the (modelled) image bytes", "image_upload_s_modelled"),
        ("Perceives (AX walk, capture, encode)", "perceive_s"),
        ("Acts", "act_s"),
        ("Settle waits", "settle_wait_s"),
        ("Owner time at guard cards / questions (excluded above)", "owner_wait_s"),
    ):
        lines.append(f"| {label} | {_fmt(o[b][key])} | {_fmt(o[a][key])} |")
    lines += [
        "",
        "### Per task",
        "",
        "| Task | Model calls | Screenshots / perceives | Prompt text KB / call "
        "| Listed / sent / tree elements | False no-effect | Agent s | Agent s per act | Success |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for row in report["scenarios"]:
        x, y = row[b], row[a]
        lines.append(
            f"| {row['title']} "
            f"| {y['model_calls']} (was {x['model_calls']}) "
            f"| {y['image_captures']}/{y['perceives']} "
            f"(was {x['image_captures']}/{x['perceives']}) "
            f"| {y['prompt_text_bytes_per_call'] / 1024:,.1f} "
            f"(was {x['prompt_text_bytes_per_call'] / 1024:,.1f}) "
            f"| {y['elements_listed_avg']:g} / {y['elements_sent_avg']:g} / {y['tree_nodes_max']} "
            f"(was {x['elements_listed_avg']:g}) "
            f"| {y['false_no_effect']} (was {x['false_no_effect']}) "
            f"| {y['agent_s']:g} (was {x['agent_s']:g}) "
            f"| {y['agent_s_per_act']:g} (was {x['agent_s_per_act']:g}) "
            f"| {_fmt(y['success'])} / {y['verified']} (was {_fmt(x['success'])}) |"
        )
    return "\n".join(lines) + "\n"


# --- attribution: Lane A with one change reverted at a time ----------------------------------

#: Each Lane A change that has a switch, and the baseline value of that switch.
ABLATIONS: dict[str, dict[str, Any]] = {
    "A1 low thinking": {"deep_think": True},
    "A2 image-less pre-checks and polls": {"capture_always": True},
    "A3 JPEG at 1440 px": {"image_mime": "image/png", "image_width": 1920, "image_height": 1200},
    "A4 notes and action in one reply": {"multi_call": False},
    "A5 settle re-read": {"settle_ms": 0},
    "A6 typing in routines": {"routine_typing": False},
    "A7 200 prioritised elements": {"list_limit": 400, "prioritize": False},
}
ATTRIBUTED = (
    "model_calls",
    "acts",
    "image_captures",
    "prompt_text_bytes",
    "prompt_image_bytes_modelled",
    "false_no_effect",
    "blind_retries",
    "agent_s",
)


def ablate(
    scenarios: Sequence[Scenario] = BENCHMARK,
    latency: Latency | None = None,
    base: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """For each change: totals over ``scenarios`` with only that change reverted, and how
    much worse than Lane A that is (what the change alone is worth, given the others)."""
    from dataclasses import replace

    latency = latency or Latency()

    def totals(mode: Mode) -> dict[str, Any]:
        metrics = [run_scenario(s, mode, latency).metrics() for s in scenarios]
        out = {k: round(sum(m[k] for m in metrics), 2) for k in ATTRIBUTED}
        out["successes"] = sum(1 for m in metrics if m["success"])
        return out

    lane_a = base or totals(LANE_A)
    result: dict[str, Any] = {"lane_a": lane_a, "reverted": {}}
    for name, change in ABLATIONS.items():
        reverted = totals(replace(LANE_A, name=f"lane_a without {name}", **change))
        result["reverted"][name] = {
            "totals": reverted,
            "cost_of_reverting": {k: round(reverted[k] - lane_a[k], 2) for k in ATTRIBUTED},
        }
    return result


def markdown_ablation(ablation: dict[str, Any]) -> str:
    lines = [
        "### What each change is worth (Lane A with that one change reverted, 7 tasks summed)",
        "",
        "| Reverted | Model calls | Acts | Screenshots | Prompt text KB | Image KB (modelled) "
        "| False no-effect | Blind retries | Agent s | Tasks ok |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    base = ablation["lane_a"]
    lines.append(
        f"| (none: Lane A) | {base['model_calls']:g} | {base['acts']:g} "
        f"| {base['image_captures']:g} "
        f"| {base['prompt_text_bytes'] / 1024:,.0f} "
        f"| {base['prompt_image_bytes_modelled'] / 1024:,.0f} "
        f"| {base['false_no_effect']:g} | {base['blind_retries']:g} | {base['agent_s']:g} "
        f"| {base['successes']} |"
    )
    for name, entry in ablation["reverted"].items():
        t, d = entry["totals"], entry["cost_of_reverting"]
        lines.append(
            f"| {name} | {t['model_calls']:g} ({d['model_calls']:+g}) "
            f"| {t['acts']:g} ({d['acts']:+g}) "
            f"| {t['image_captures']:g} ({d['image_captures']:+g}) "
            f"| {t['prompt_text_bytes'] / 1024:,.0f} ({d['prompt_text_bytes'] / 1024:+,.0f}) "
            f"| {t['prompt_image_bytes_modelled'] / 1024:,.0f} "
            f"({d['prompt_image_bytes_modelled'] / 1024:+,.0f}) "
            f"| {t['false_no_effect']:g} ({d['false_no_effect']:+g}) "
            f"| {t['blind_retries']:g} ({d['blind_retries']:+g}) "
            f"| {t['agent_s']:g} ({d['agent_s']:+g}) | {t['successes']} |"
        )
    return "\n".join(lines) + "\n"
