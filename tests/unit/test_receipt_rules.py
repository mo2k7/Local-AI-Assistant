from dataclasses import replace

import pytest

from agent_host.contracts.types.receipts import ReceiptRecord, TaskCounts
from agent_host.contracts.types.task_context import new_task_id
from agent_host.core.services.receipt_rules import compute_outcome, sanitize_display, title_from_prompt


@pytest.fixture
def record():
    return ReceiptRecord(1, new_task_id(), 'prompt', None, (), 'request', 'session',
                         'Task', 'direct', False, 'finished', 'completed', None,
                         100, 200, None, None, None, 200, (), 0, 0, (), 0, (), 0, (), 0,
                         (), TaskCounts(), None)


@pytest.mark.parametrize('counts,expected', [
    (TaskCounts(), 'succeeded'),
    (TaskCounts(performed=2, skipped=1), 'partlySucceeded'),
    (TaskCounts(skipped=1), 'failed'),
    (TaskCounts(approvals=1, approvals_denied=1), 'succeeded'),
])
def test_outcomes_from_host_counts(record, counts, expected):
    assert compute_outcome(replace(record, counts=counts), now_ms=300) == expected


@pytest.mark.parametrize('ending,expected', [
    ('cancelled', 'stoppedByYou'), ('timed_out', 'failed'), ('disconnected', 'failed'),
    ('interrupted', 'failed'),
])
def test_ending_outcomes(record, ending, expected):
    assert compute_outcome(replace(record, ending=ending), now_ms=300) == expected


def test_undone_latched_and_running_unknown(record):
    assert compute_outcome(replace(record, state='running'), now_ms=300) is None
    assert compute_outcome(replace(record, undone_at_ms=250), now_ms=300) == 'undone'


def test_sanitize_escapes_bidi_and_truncates():
    cleaned = sanitize_display('\u202eevil\0' * 50, max_chars=120)
    assert cleaned.startswith('\\u202e') and len(cleaned) <= 120
    assert '\u202e' not in cleaned and '\0' not in cleaned
    assert title_from_prompt('\nTidy\nmore') == 'Tidy'
    assert title_from_prompt(' \n ') == 'Untitled task'
