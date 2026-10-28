"""arch.db retention (integrator's store audit, 2026-10-27): nothing Session 7 keeps grows without
bound. Captured tables and archived tool results age out after their period; the per-call
usage journal keeps 3 months of per-call detail; owner evidence of other kinds is never touched by these sweeps.
Evidence rows carry a real creation time (they were stored with 0, so nothing could age)."""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest

from agent_host.adapters.storage.arch_store import ArchStore
from agent_host.contracts.types.memory_arch import EvidenceKind

DAY_MS = 86_400_000


@pytest.fixture
def clock():
    return {"ms": 2_000 * DAY_MS}


@pytest.fixture
def store(tmp_path: Path, clock) -> ArchStore:
    return ArchStore(tmp_path / "mem", key=b"r" * 32, clock_ms=lambda: clock["ms"])


def _count(store: ArchStore, kind: EvidenceKind) -> int:
    return int(store._read("SELECT COUNT(*) AS n FROM evidence WHERE kind=?",
                           (kind.value,))[0]["n"])


def test_evidence_is_stamped_with_when_it_was_stored(store, clock):
    ref = store.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"a,b\n1,2\n")
    assert ref.created_ms == clock["ms"]
    assert store.ref(ref.evidence_id).created_ms == clock["ms"]


def test_captured_tables_and_archived_results_age_out_and_nothing_else(store, clock):
    from agent_host.adapters.storage.arch_store import store_maintenance

    old_table = store.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"old")
    old_archive = store.put(scope="general", kind=EvidenceKind.COMPACTION_INPUT, data=b"old")
    kept_kinds = [kind for kind in EvidenceKind
                  if kind not in (EvidenceKind.ARTIFACT, EvidenceKind.COMPACTION_INPUT)]
    others = [store.put(scope="general", kind=kind, data=b"owner " + kind.value.encode())
              for kind in kept_kinds]
    clock["ms"] += 31 * DAY_MS
    fresh = store.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"fresh")
    removed = store_maintenance(store, now_ms=clock["ms"])
    assert removed["evidence"] == 2
    assert store.ref(old_table.evidence_id) is None and store.ref(old_archive.evidence_id) is None
    assert store.ref(fresh.evidence_id) is not None
    assert all(store.ref(ref.evidence_id) is not None for ref in others)


def test_the_usage_journal_keeps_three_months_of_per_call_detail(store, clock):
    import asyncio
    from types import SimpleNamespace

    from agent_host.adapters.storage.arch_store import store_maintenance
    from agent_host.contracts.types.usage import ModelCallUsage
    from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
    from agent_host.core.accounting.usage_journal import UsageJournal

    def record(call_id: str, at_ms: int) -> None:
        journal = UsageJournal(store, DEFAULT_CATALOG, clock_ms=lambda: at_ms,
                               local_day=lambda _ms: "2026-10-27",
                               attribution=lambda: ("s", "r"))
        usage = ModelCallUsage("gemini-2.5-flash", prompt_tokens=10, candidates_tokens=1,
                               thoughts_tokens=0)
        journal.observe(SimpleNamespace(**{**usage.__dict__, "call_id": call_id}))
        asyncio.run(journal.flush())

    record("old", clock["ms"] - 93 * DAY_MS)
    record("recent", clock["ms"] - 30 * DAY_MS)
    removed = store_maintenance(store, now_ms=clock["ms"])
    assert removed["usage_calls"] == 1
    assert [e.call_id for e in store.entries(limit=10)] == ["recent"]


def test_an_older_file_stamps_its_undated_evidence_so_it_gets_a_full_period(tmp_path, clock):
    from agent_host.adapters.storage.arch_store import store_maintenance

    first = ArchStore(tmp_path / "mem", key=b"r" * 32, clock_ms=lambda: clock["ms"])
    ref = first.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"legacy")
    first._conn.close()
    conn = sqlite3.connect(tmp_path / "mem" / "arch.db")
    conn.execute("UPDATE evidence SET created_ms=0")
    conn.execute("UPDATE arch_schema SET version=1")
    conn.commit()
    conn.close()
    clock["ms"] += 5 * DAY_MS
    again = ArchStore(tmp_path / "mem", key=b"r" * 32, clock_ms=lambda: clock["ms"])
    assert again.ref(ref.evidence_id).created_ms == clock["ms"]
    clock["ms"] += 29 * DAY_MS
    assert store_maintenance(again, now_ms=clock["ms"])["evidence"] == 0   # not yet 30 days
    clock["ms"] += 2 * DAY_MS
    assert store_maintenance(again, now_ms=clock["ms"])["evidence"] == 1


def test_the_sweep_runs_in_the_background_and_stops_with_the_services(store, clock):
    import asyncio

    from agent_host.composition import MemoryArchServices, _wire_store_maintenance

    old = store.put(scope="general", kind=EvidenceKind.ARTIFACT, data=b"old",
                    created_ms=clock["ms"] - 40 * DAY_MS)

    async def scenario():
        services = MemoryArchServices(store=None, gemini_client=None)
        _wire_store_maintenance(services, store, first_s=0.01, every_s=0.01)
        for _ in range(100):
            if store.ref(old.evidence_id) is None:
                break
            await asyncio.sleep(0.02)
        await services.stop()
        return services.maintenance

    assert asyncio.run(scenario()) is None
    assert store.ref(old.evidence_id) is None


def test_context_manifests_are_capped_and_dropped_ones_leave_no_row(store, clock):
    """Session 2's soak (200 prompts) grew arch.db ~15 KB a prompt through manifests: the log
    keeps the newest MAX_KEPT (the inspector and receipts read recent prompts) and a dropped
    one is deleted, not tombstoned; the sweep clears tombstones an older build left."""
    from agent_host.adapters.storage.arch_store import store_maintenance
    from agent_host.core.knowledge import manifests
    from agent_host.core.knowledge.manifests import ManifestLog
    from agent_host.memory.context_compose import PromptComposer

    log = ManifestLog(store, store)
    _text, manifest = PromptComposer().compose(prompt="hello there", recent_turns=())
    for n in range(manifests.MAX_KEPT + 40):
        log.write(f"req-{n}", "chat-1", manifest)
    assert _count(store, EvidenceKind.CONTEXT_MANIFEST) <= manifests.MAX_KEPT
    assert log.get_any_scope(f"req-{manifests.MAX_KEPT + 39}") is not None   # the newest kept
    assert log.get_any_scope("req-0") is None
    stale = store.put(scope="general", kind=EvidenceKind.CONTEXT_MANIFEST, data=b"{}")
    store.forget(stale.evidence_id)                       # an older build's tombstone
    store_maintenance(store, now_ms=clock["ms"])
    assert store.ref(stale.evidence_id) is None
