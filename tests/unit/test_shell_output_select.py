"""Selection must preserve diagnostic locations without exceeding the model budget."""

from __future__ import annotations

import re

import pytest

from agent_host.adapters.tools.shell.output import select_for_model


def test_three_buried_errors_and_exact_omitted_line_ranges() -> None:
    lines = [f"building object {i:05d}\n" for i in range(1, 50_001)]
    for i in (4_000, 25_000, 45_000):
        lines[i - 1] = f"src/part{i}.c:17:3: error: missing declaration\n"
    selected = select_for_model("".join(lines), 30_000)
    assert len(selected.text) <= 30_000
    kept = set(range(1, 41)) | set(range(49_881, 50_001))
    for i in (4_000, 25_000, 45_000):
        kept.update(range(i - 2, i + 3))
        assert "".join(lines[i - 3:i + 2]) in selected.text
    omitted = {i for a, b in selected.omitted_ranges for i in range(a, b + 1)}
    assert omitted == set(range(1, 50_001)) - kept
    markers = tuple((int(a), int(b)) for a, b in
                    re.findall(r"… \[lines (\d+)–(\d+) omitted\] …", selected.text))
    assert markers == selected.omitted_ranges
    assert selected.text.startswith("".join(lines[:40]))
    assert selected.text.endswith("".join(lines[-120:]))


@pytest.mark.parametrize("text", ["", "hello", "one\ntwo\n", "a\rline\u2028same\n"])
def test_short_output_is_unchanged(text: str) -> None:
    selected = select_for_model(text, 30_000)
    assert selected.text is text
    assert selected.omitted_ranges == ()


def test_ten_thousand_errors_keep_head_tail_and_budget() -> None:
    lines = [f"src/{i}.py:12: error: failure {i}\n" for i in range(10_000)]
    selected = select_for_model("".join(lines), 30_000)
    assert len(selected.text) <= 30_000
    assert selected.text.startswith("".join(lines[:40]))
    assert selected.text.endswith("".join(lines[-120:]))
    assert selected.omitted_ranges


def test_warnings_never_displace_errors() -> None:
    lines = [f"src/{i}.c:2: warning: long warning {i}\n" for i in range(5_000)]
    lines[4_000] = "FAILED critical_test\n"
    selected = select_for_model("".join(lines), 12_000)
    assert "FAILED critical_test\n" in selected.text
    assert len(selected.text) <= 12_000


@pytest.mark.parametrize("cap", [0, 1, 5, 30, 160, 1_000, 30_000])
def test_long_lines_unicode_and_tiny_budgets_are_bounded(cap: int) -> None:
    text = "".join(f"{i}: " + "🌍" * 1_000 + "\n" for i in range(200))
    selected = select_for_model(text, cap)
    assert len(selected.text) <= cap
    assert all(1 <= a <= b <= 200 for a, b in selected.omitted_ranges)
    assert list(selected.omitted_ranges) == sorted(selected.omitted_ranges)


def test_one_oversized_line_keeps_its_two_ends() -> None:
    selected = select_for_model("begin " + "x" * 300_000 + " end\n", 30_000)
    assert selected.text.startswith("begin ") and selected.text.endswith(" end\n")
    assert len(selected.text) <= 30_000
    assert selected.omitted_ranges == ()  # partially retained, not an omitted line


def test_only_lf_is_a_line_boundary() -> None:
    text = "\u2028" * 50_000 + "tail"
    selected = select_for_model(text, 1_000)
    assert selected.omitted_ranges == ()
    assert selected.text.endswith("tail")


def test_python_exception_names_are_diagnostics() -> None:
    lines = [f"building object {i}\n" for i in range(5_000)]
    lines[2_000] = "ModuleNotFoundError: No module named fixture\n"
    assert lines[2_000] in select_for_model("".join(lines), 10_000).text


def test_errors_at_head_tail_boundaries_keep_their_context() -> None:
    lines = [f"building object {i}\n" for i in range(5_000)]
    for i in (39, 4_880):
        lines[i] = f"src/{i}.c:2: error: missing symbol\n"
    selected = select_for_model("".join(lines), 10_000)
    for i in (39, 4_880):
        assert "".join(lines[i - 2:i + 3]) in selected.text


def test_long_head_and_tail_cannot_starve_buried_diagnostic_context() -> None:
    lines = [f"progress {i}: " + "." * 230 + "\n" for i in range(1000)]
    for index in (400, 403):
        lines[index] = f"broken.c:{index}:5: error: missing_symbol_{index}\n"
    selected = select_for_model("".join(lines), 30_000)
    assert len(selected.text) <= 30_000
    assert "progress 0:" in selected.text and "progress 999:" in selected.text
    for index in (400, 403):
        assert "".join(lines[index - 2:index + 3]) in selected.text
