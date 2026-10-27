"""Session 3: the spend store file (atomic, private, refuses tampered files)."""

import json
import os
import stat

import pytest

from agent_host.adapters.storage.spend_store import JsonSpendStore
from agent_host.contracts.ports.spend import SpendState
from agent_host.contracts.types.errors import AdapterError


def test_missing_file_loads_none(tmp_path):
    assert JsonSpendStore(tmp_path / "mission" / "spend.json").load() is None


def test_round_trip_atomic_and_private_mode(tmp_path):
    path = tmp_path / "mission" / "spend.json"
    store = JsonSpendStore(path)
    store.save(SpendState("2026-10-26", 1.25, True, 5.0))
    assert store.load() == SpendState("2026-10-26", 1.25, True, 5.0)
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert stat.S_IMODE(path.parent.stat().st_mode) == 0o700
    assert json.loads(path.read_text())["version"] == 1
    assert [p.name for p in path.parent.iterdir()] == ["spend.json"]   # no temp left behind


def test_no_limit_round_trips_as_null(tmp_path):
    store = JsonSpendStore(tmp_path / "spend.json")
    store.save(SpendState("2026-10-26", 0.0, False, None))
    assert store.load().limit_usd is None


@pytest.mark.parametrize("body", [
    "not json", "[]", '{"version": 2}',
    '{"version": 1, "day": 5, "spent_usd": 0, "estimated": false, "limit_usd": null}',
    '{"version": 1, "day": "d", "spent_usd": -1, "estimated": false, "limit_usd": null}',
    '{"version": 1, "day": "d", "spent_usd": "1", "estimated": false, "limit_usd": null}',
    '{"version": 1, "day": "d", "spent_usd": 1, "estimated": 1, "limit_usd": null}',
    '{"version": 1, "day": "d", "spent_usd": 1, "estimated": false, "limit_usd": 0}',
])
def test_wrong_types_raise_adapter_error(tmp_path, body):
    path = tmp_path / "spend.json"
    path.write_text(body)
    with pytest.raises(AdapterError):
        JsonSpendStore(path).load()


def test_oversized_file_refused(tmp_path):
    path = tmp_path / "spend.json"
    path.write_text(" " * (64 * 1024 + 1))
    with pytest.raises(AdapterError):
        JsonSpendStore(path).load()


def test_symlink_refused(tmp_path):
    real = tmp_path / "real.json"
    real.write_text('{"version": 1, "day": "d", "spent_usd": 0, "estimated": false, '
                    '"limit_usd": null}')
    link = tmp_path / "spend.json"
    os.symlink(real, link)
    with pytest.raises(AdapterError):
        JsonSpendStore(link).load()


def test_quarantine_moves_corrupt_file_aside(tmp_path):
    path = tmp_path / "spend.json"
    path.write_text("garbage")
    store = JsonSpendStore(path)
    store.quarantine()
    assert not path.exists() and (tmp_path / "spend.json.corrupt").read_text() == "garbage"
