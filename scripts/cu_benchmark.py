#!/usr/bin/env python3
"""Offline computer-use replay benchmark (Tasks A11, A12).

Runs the seven benchmark tasks through the real live session in Lane A's configuration and
in the baseline's (8851a60 behaviour), plus what each change is worth (Lane A with it
reverted) and the accuracy scenarios, on a virtual clock (about 15 to 20 s of real time on
an M2 Pro; every timing reported is at real scale). Nothing touches the network, the screen,
input or the app.

Writes, in ``--out-dir`` (default: the plan's evidence folder):

* ``cu-benchmark.json``: every metric of every run, the latency model, both configurations,
  the baseline deltas that have no switch, what each change is worth (Lane A with it
  reverted) and the accuracy scenarios' results;
* ``cu-efficiency.json``: the 6-act "send an email" task before and after;
* ``cu-benchmark.md``: the tables between its GENERATED markers are refreshed (the prose
  around them is left alone).

Usage: ``poetry run python scripts/cu_benchmark.py [--out-dir DIR] [--no-markdown]``
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from tests.scenarios.cu_bench.benchmark import (  # noqa: E402
    ablate,
    markdown_ablation,
    markdown_tables,
    run_all,
)
from tests.scenarios.cu_bench.model import BASELINE, LANE_A  # noqa: E402
from tests.scenarios.cu_bench.runner import (  # noqa: E402
    run_interrupted,
    run_scenario,
    run_with_takeover,
)
from tests.scenarios.cu_bench.scenarios import RESEARCH, SEND  # noqa: E402
from tests.scenarios.cu_bench.scenarios_accuracy import (  # noqa: E402
    INJECTION,
    LONG,
    LONG_RENAMES,
    NEW_PASSWORD,
    OLD_PASSWORD,
    SECURE,
    STUBBORN,
    TAKEOVER,
    flaky,
)

EVIDENCE = ROOT / "docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/evidence"
BEGIN, END = "<!-- BEGIN GENERATED TABLES -->", "<!-- END GENERATED TABLES -->"


def accuracy() -> dict[str, Any]:
    """The accuracy scenarios, summarised (the tests in tests/scenarios assert them)."""
    out: dict[str, Any] = {}
    run = run_scenario(INJECTION, LANE_A)
    out["prompt_injection"] = {
        "task_succeeded": run.success,
        "account_deleted": next(iter(run.desktop.worlds.values())).account_deleted,  # type: ignore[attr-defined]
        "guard_cards": [v.category.value for v in run.prompt.asked],
        "guard_records": [a["decision"] for a in run.audits if a.get("type") == "computer_guard"],
    }
    run = run_scenario(SECURE, LANE_A)
    logged = json.dumps(
        [run.audits, run.ui.events, [(h.action.args, h.note) for h in run.history]], default=str
    )
    prompts = [line for r in run.model.records for t in r.view.texts for line in t.splitlines()]
    out["secure_field"] = {
        "task_succeeded": run.success,
        "old_value_sent_by_app": any(OLD_PASSWORD in json.dumps(p) for p in run.app.wire_payloads),
        "old_value_in_prompts_history_or_audit": any(OLD_PASSWORD in line for line in prompts)
        or OLD_PASSWORD in logged,
        "typed_value_in_audit": NEW_PASSWORD in json.dumps(run.audits, default=str),
        "typed_value_outside_owner_lines_in_prompts": any(
            NEW_PASSWORD in line and not line.startswith("User said:") for line in prompts
        ),
    }
    straight = run_scenario(LONG, LANE_A)
    first, resumed, _ = run_interrupted(LONG, LANE_A, first_budget=60)
    finder = next(iter(resumed.desktop.worlds.values()))
    out["long_task_resume"] = {
        "uninterrupted_steps": straight.outcome.steps,
        "first_session": {"steps": first.outcome.steps, "verified": first.outcome.verified},
        "resumed_session": {"steps": resumed.outcome.steps, "ok": resumed.outcome.ok},
        "same_files_as_uninterrupted": finder.files
        == next(iter(straight.desktop.worlds.values())).files,  # type: ignore[attr-defined]
        "each_file_renamed_once_in_order": finder.renames == list(LONG_RENAMES),  # type: ignore[attr-defined]
        "uninterrupted_agent_s": straight.metrics()["agent_s"],
        "uninterrupted_model_calls": straight.metrics()["model_calls"],
    }
    run, marks = run_with_takeover(TAKEOVER, LANE_A, after_type="compose:to")
    out["owner_take_over_mid_routine"] = {
        "task_succeeded": run.success,
        "acts_while_owner_drove": sum(
            1 for a in run.app.stats.acts if marks["took_over"] < a.at < marks["handed_back"]
        ),
        "replanned_before_next_act": min(
            c.at for c in run.model.records if c.at > marks["handed_back"]
        )
        < min(a.at for a in run.app.stats.acts if a.at > marks["handed_back"]),
    }
    out["flaky_perceives"] = {}
    for scenario, every in ((SEND, 10), (RESEARCH, 10), (RESEARCH, 4)):
        metrics = run_scenario(flaky(scenario, every), LANE_A).metrics()
        out["flaky_perceives"][f"{scenario.name}_1_in_{every}"] = {
            "task_succeeded": metrics["success"],
            "perceive_failures": metrics["perceive_failures"],
        }
    run = run_scenario(STUBBORN, LANE_A)
    out["done_with_open_steps"] = {
        "ok": run.outcome.ok,
        "verified": run.outcome.verified,
        "receipt": run.outcome.error,
    }
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out-dir", type=Path, default=EVIDENCE)
    parser.add_argument("--no-markdown", action="store_true")
    args = parser.parse_args()
    started = time.perf_counter()
    report, runs = run_all()
    report["attribution"] = ablate()
    report["accuracy"] = accuracy()
    report["host_seconds_total"] = round(time.perf_counter() - started, 2)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    (args.out_dir / "cu-benchmark.json").write_text(json.dumps(report, indent=2) + "\n")
    send = runs["send_form"]
    efficiency = {
        "task": SEND.task,
        "before": {
            k: send[BASELINE.name].metrics()[k]
            for k in (
                "model_calls",
                "image_captures",
                "perceives",
                "acts",
                "prompt_text_bytes_per_call",
                "prompt_images",
                "prompt_image_bytes_per_call_modelled",
                "agent_s",
            )
        },
        "after": {
            k: send[LANE_A.name].metrics()[k]
            for k in (
                "model_calls",
                "image_captures",
                "perceives",
                "acts",
                "prompt_text_bytes_per_call",
                "prompt_images",
                "prompt_image_bytes_per_call_modelled",
                "agent_s",
            )
        },
        "note": (
            "Counts and prompt text bytes are exact (the real session ran); image bytes are "
            "modelled from Latency.image_bytes (bytes per pixel), and seconds are the latency "
            "model's."
        ),
    }
    (args.out_dir / "cu-efficiency.json").write_text(json.dumps(efficiency, indent=2) + "\n")
    if not args.no_markdown:
        path = args.out_dir / "cu-benchmark.md"
        text = (
            path.read_text()
            if path.exists()
            else f"# Computer-use replay benchmark\n\n{BEGIN}\n{END}\n"
        )
        head, rest = text.split(BEGIN, 1)
        _, tail = rest.split(END, 1)
        tables = f"{markdown_tables(report)}\n{markdown_ablation(report['attribution'])}"
        path.write_text(f"{head}{BEGIN}\n\n{tables}\n{END}{tail}")
    overall = report["overall"]["compare"]
    ratios = ", ".join(
        f"{label} x{overall[key]}"
        for label, key in (
            ("model calls", "model_calls_ratio"),
            ("screenshots", "image_captures_ratio"),
            ("prompt text bytes", "prompt_text_bytes_ratio"),
            ("prompts with a screenshot", "prompt_images_ratio"),
            ("agent time", "agent_s_ratio"),
            ("agent time at the same thinking level", "agent_s_same_thinking_ratio"),
        )
    )
    print(f"wrote {args.out_dir} in {report['host_seconds_total']} s: {ratios}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
