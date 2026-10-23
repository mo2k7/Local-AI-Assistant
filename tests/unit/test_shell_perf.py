"""Equivalence and performance budgets for the shell tool's pure-Python core.

``test_optimisations_preserve_every_classification_and_redaction`` compares
``classify()`` and ``redact()`` against a snapshot taken from the code before
any optimisation (``tests/fixtures/shell/perf_equivalence.json``): every field
of every assessment over the workload corpus, and the exact redacted bytes of
every sample. It never skips. Regenerate the snapshot only for an intentional
behaviour change: ``poetry run python -m tests.unit.shell_perf_workload --snapshot``.

The time budgets below are about 3x the post-optimisation numbers measured on
the development Mac (see
``docs/superpowers/plans/2026-10-22-tools-shell-cu-speed/evidence/shell-perf.md``),
scaled up again while coverage tracing is active. A slowdown shows up as a
failure, while ordinary machine noise does not. Set ``AI_AGENT_SKIP_PERF=1``
to skip the budgets on slow or loaded machines.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.redact import redact

from .shell_perf_workload import (
    SNAPSHOT_PATH,
    Workload,
    build_workload,
    fuzz_samples,
    load_corpus,
    mixed_output,
    normalize,
    redaction_samples,
    reference_redact,
    run_entry,
    sha,
)


@pytest.fixture(scope="module")
def workload(tmp_path_factory: pytest.TempPathFactory) -> Workload:
    return build_workload(tmp_path_factory.mktemp("shell-perf"))


@pytest.fixture(scope="module")
def snapshot() -> dict:
    return json.loads(SNAPSHOT_PATH.read_text(encoding="utf-8"))


# ---------------------------------------------------------------------------
# Equivalence (never skipped)
# ---------------------------------------------------------------------------


def test_optimisations_preserve_every_classification_and_redaction(
    workload: Workload, snapshot: dict
) -> None:
    corpus = load_corpus()
    expected = snapshot["classify"]
    assert [(e["section"], e["cwd"], e["command"]) for e in expected] == [
        (e.section, e.cwd, e.command) for e in corpus
    ], "corpus changed: regenerate the snapshot from the pre-optimisation code"
    mismatches = []
    for entry, want in zip(corpus, expected, strict=True):
        got = normalize(run_entry(workload, entry), workload.base)
        if got != want["result"]:
            mismatches.append((entry.cwd, entry.command, want["result"], got))
    assert not mismatches, mismatches[:5]

    samples = dict(redaction_samples())
    samples["mixed_1mb"] = mixed_output()
    for want in snapshot["redact"]:
        out = redact(samples[want["name"]])
        assert (len(out), sha(out)) == (want["length"], want["sha256"]), want["name"]
    fuzz = [redact(text) for text in fuzz_samples()]
    assert sha("\x00".join(fuzz)) == snapshot["redact_fuzz_sha256"]
    for text, want_out in snapshot["redact_examples"].items():
        assert redact(text) == want_out, text


def test_redact_matches_the_sequential_reference_on_fuzz() -> None:
    # Differential check against the original one-pattern-at-a-time algorithm.
    for text in fuzz_samples(1500):
        assert redact(text) == reference_redact(text), text


def test_corpus_covers_the_workload(workload: Workload) -> None:
    corpus = load_corpus()
    sections = {e.section for e in corpus}
    assert {"typical", "walk", "adversarial"} <= sections
    assert len(corpus) >= 400
    assert (workload.app / ".git" / "objects" / "pack").is_dir()
    assert len(list((workload.app / ".venv").rglob("*"))) >= 5000
    assert len(list((workload.app / "node_modules").rglob("*"))) >= 8000
    assert (workload.app / "src" / "app" / "config" / ".env.example").is_file()
    assert (workload.home / ".ssh" / "id_rsa").is_file()
    assert (workload.home / "Library" / "Keychains").is_dir()


def test_snapshot_file_is_current_format(snapshot: dict) -> None:
    assert set(snapshot) == {"classify", "redact", "redact_fuzz_sha256", "redact_examples"}
    assert Path(SNAPSHOT_PATH).name == "perf_equivalence.json"
