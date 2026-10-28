"""Spec §21.2: a run's usage in its inspector, from the per-call journal. Measured and estimated
cost kept apart, calls that may have been charged counted and never priced at $0, and nothing
but counts, model names and amounts on the wire. UI-only, like every memory-arch method."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.usage import ModelCallUsage
from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
from agent_host.core.accounting.usage_journal import UsageJournal
from agent_host.core.use_cases.manage_memory_arch import MemoryArchUseCases

RUN = "run-" + "a" * 32
OTHER = "run-" + "b" * 32


class _Client:
    def __init__(self, owner: bool) -> None:
        self.is_local_owner = owner
        self.sent: list[dict] = []

    async def send(self, data: bytes) -> None:
        self.sent.append(json.loads(data))


def _rpc(handlers, params, *, owner=True):
    client = _Client(owner)
    asyncio.run(handlers["arch.run_usage"](SimpleNamespace(id="rpc-1", params=params), client))
    reply = client.sent[-1]
    return reply if "error" in reply else json.loads(reply["result"]["content"])


def _call(call_id: str, model: str = "gemini-2.5-flash") -> SimpleNamespace:
    usage = ModelCallUsage(model, prompt_tokens=1_000_000, candidates_tokens=1_000_000,
                           thoughts_tokens=0)
    return SimpleNamespace(**{**usage.__dict__, "call_id": call_id})


@pytest.fixture
def world(tmp_path: Path):
    who = {"request": f"{RUN}.1"}
    journal = UsageJournal(ArchStore(tmp_path / "mem", key=b"k" * 32), DEFAULT_CATALOG,
                           clock_ms=lambda: 1_793_000_000_000,
                           local_day=lambda _ms: "2026-10-27",
                           attribution=lambda: ("s1", who["request"]))
    handlers = MemoryArchUseCases(manifests=None, usage_journal=journal).handlers()
    return journal, who, handlers


def test_a_runs_usage_keeps_measured_estimated_and_possibly_charged_apart(world):
    journal, who, handlers = world
    journal.observe(_call("c1"))                                  # $2.80 measured
    who["request"] = f"{RUN}.2"                                   # after a rewind: same run
    journal.observe(_call("c2"))
    journal.observe_attempt(SimpleNamespace(call_id="c3", model="gemini-2.5-flash",
                                            outcome="failed"))
    who["request"] = f"{OTHER}.1"
    journal.observe(_call("c4"))                                  # another run's

    got = _rpc(handlers, {"run_id": RUN})                         # not flushed yet: it flushes

    assert got["run_id"] == RUN and got["calls"] == 3
    assert got["measured_usd"] == "5.60" and got["estimated_usd"] == "0"
    assert got["possibly_charged_calls"] == 1 and got["unpriced_calls"] == 1
    assert got["models"] == [{"model": "gemini-2.5-flash", "calls": 3, "usd": "5.60"}]
    assert set(got) == {"run_id", "calls", "measured_usd", "estimated_usd",
                        "possibly_charged_calls", "unpriced_calls", "models"}
    assert _rpc(handlers, {"run_id": OTHER})["calls"] == 1


def test_a_run_without_calls_yet_is_all_zero(world):
    _journal, _who, handlers = world
    got = _rpc(handlers, {"run_id": "run-" + "c" * 32})
    assert got["calls"] == 0 and got["measured_usd"] == "0" and got["models"] == []


def test_only_the_mac_app_asks_and_only_for_a_run_id(world):
    _journal, _who, handlers = world
    assert _rpc(handlers, {"run_id": RUN}, owner=False)["error"]["data"]["reason"] == \
        "owner_auth_required"
    for bad in ({}, {"run_id": "run-xyz"}, {"run_id": f"{RUN}.1"}, {"run_id": 7}):
        assert _rpc(handlers, bad)["error"]["data"]["reason"] == "invalid_params"


def test_without_a_journal_the_method_isnt_offered():
    assert "arch.run_usage" not in MemoryArchUseCases(manifests=None).handlers()


def test_one_prompts_usage_for_its_receipt(world):
    """Session 1's receipts (Usage tab): the same honest split, per prompt."""
    from agent_host.core.accounting.usage_journal import request_usage_wire

    journal, who, _handlers = world
    journal.observe(_call("c1"))                                  # RUN.1
    who["request"] = f"{RUN}.2"
    journal.observe(_call("c2"))
    journal.observe_attempt(SimpleNamespace(call_id="c3", model="gemini-2.5-flash",
                                            outcome="cancelled"))
    got = asyncio.run(journal.request_usage(f"{RUN}.2", session_id="s1"))
    assert got["request_id"] == f"{RUN}.2" and "run_id" not in got
    assert got["calls"] == 2 and got["measured_usd"] == "2.80"
    assert got["possibly_charged_calls"] == 1 and got["unpriced_calls"] == 1
    assert request_usage_wire("nope", [])["calls"] == 0
