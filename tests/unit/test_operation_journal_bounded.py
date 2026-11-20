"""The operation journal stays bounded (soak gate, 2026-10-27).

`reliability/operation_journal.jsonl` gets two lines for every file change (before and after,
with both paths) and nothing reads it back, but it was append-only with no limit: it grew for
as long as the owner used the agent. It now keeps the newest records only.
"""

from __future__ import annotations

import json

from agent_host.core.reliability import OperationJournal


def _lines(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def test_the_journal_keeps_only_the_newest_records(tmp_path) -> None:
    path = tmp_path / "reliability" / "operation_journal.jsonl"
    journal = OperationJournal(path, max_records=10)
    for n in range(35):
        journal.record({"phase": "after_mutation", "op": "move", "n": n})

    kept = [row["n"] for row in _lines(path)]
    assert len(kept) <= 20  # never more than twice the cap between trims
    assert kept == list(range(35 - len(kept), 35))  # the newest, in order
    assert len(kept) >= 10


def test_a_restarted_journal_keeps_bounding_what_an_earlier_run_left(tmp_path) -> None:
    path = tmp_path / "reliability" / "operation_journal.jsonl"
    path.parent.mkdir(parents=True)
    path.write_text("".join(json.dumps({"op": "old", "n": n}) + "\n" for n in range(500)))

    journal = OperationJournal(path, max_records=10)
    journal.record({"op": "new", "n": 500})

    kept = [row["n"] for row in _lines(path)]
    assert len(kept) <= 20
    assert kept[-1] == 500 and kept == sorted(kept)


def test_a_damaged_line_never_stops_the_journal(tmp_path) -> None:
    path = tmp_path / "reliability" / "operation_journal.jsonl"
    path.parent.mkdir(parents=True)
    path.write_text("not json\n" * 30)

    journal = OperationJournal(path, max_records=10)
    journal.record({"op": "new", "n": 1})

    lines = path.read_text().splitlines()
    assert len(lines) <= 20 and json.loads(lines[-1])["n"] == 1
