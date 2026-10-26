"""Pairing authority is narrowed immediately even when disk or startup stalls."""

import asyncio
import threading

import pytest

from agent_host.contracts.ports.owner_auth import OwnerAuthClaim, OwnerAuthResult
from agent_host.core.services.pairing_controller import PairingController


class Store:
    def __init__(self):
        self.events = []
        self.entered = threading.Event()
        self.release = threading.Event()
        self.release.set()

    def save(self, token):
        self.events.append("save-start")
        self.entered.set()
        assert self.release.wait(5)
        self.events.append("save-end")

    def revoke(self):
        self.events.append("revoke")


class Listener:
    def __init__(self, events):
        self.events = events
        self.generation = 0
        self.enabled = False
        self.entered = asyncio.Event()
        self.release = asyncio.Event()
        self.release.set()

    async def enable(self, token):
        generation = self.generation
        self.events.append("listener-start")
        self.entered.set()
        await self.release.wait()
        if generation != self.generation:
            raise RuntimeError("revoked")
        self.enabled = True

    def invalidate_now(self):
        self.generation += 1
        self.enabled = False
        self.events.append("invalidate")

    async def drain(self):
        self.events.append("drain")


class Audit:
    def __init__(self, events, fail=False):
        self.events = events
        self.fail = fail
        self.records = []

    def log_event(self, event_type, data):
        self.records.append((event_type, data))
        self.events.append("audit")
        if self.fail:
            raise RuntimeError("private data must not escape")


class Verifier:
    def __init__(self, state="verified"):
        self.state = state
        self.calls = []

    def verify(self, method, params, claim):
        self.calls.append((method, params, claim))
        return OwnerAuthResult(self.state, "asserted")


def controller(store, listener, audit=None, verifier=None, timeout=0.1):
    return PairingController(store, listener, audit or Audit(listener.events),
                             verifier or Verifier(), timeout=timeout)


def claim():
    return OwnerAuthClaim("local-fixture", True)


async def wait_for_thread(event):
    for _ in range(200):
        if event.is_set():
            return
        await asyncio.sleep(0.005)
    pytest.fail("fixture thread did not start")


@pytest.mark.asyncio
async def test_enable_verifies_exact_request_then_audits_before_activation():
    store = Store()
    events = store.events
    listener = Listener(events)
    verifier = Verifier()
    instance = controller(store, listener, verifier=verifier)
    params = {"owner_authenticated": True, "enabled": True}
    result = await instance.enable(params, claim())
    assert result.state == "enabled"
    assert result.token and result.token not in repr(result)
    assert verifier.calls == [("pairing.set_enabled", params, claim())]
    assert events == ["audit", "save-start", "save-end", "listener-start"]
    assert listener.enabled


@pytest.mark.asyncio
@pytest.mark.parametrize("enabled", [False, None, 1, "true", [], {}])
async def test_enable_rejects_every_value_other_than_literal_true(enabled):
    store = Store()
    listener = Listener(store.events)
    verifier = Verifier()
    audit = Audit(store.events)
    instance = controller(store, listener, audit=audit, verifier=verifier)
    params = {"enabled": enabled, "owner_authenticated": True}
    result = await instance.enable(params, claim())
    assert result.state == "invalid_params"
    assert not verifier.calls and not audit.records and not store.events
    assert not listener.enabled


@pytest.mark.asyncio
async def test_enable_rejects_missing_enabled_without_effects():
    store = Store()
    listener = Listener(store.events)
    verifier = Verifier()
    audit = Audit(store.events)
    instance = controller(store, listener, audit=audit, verifier=verifier)
    result = await instance.enable({"owner_authenticated": True}, claim())
    assert result.state == "invalid_params"
    assert not verifier.calls and not audit.records and not store.events


@pytest.mark.asyncio
async def test_revoke_during_pre_activation_audit_never_starts_listener():
    store = Store()
    listener = Listener(store.events)
    started = threading.Event()
    release = threading.Event()
    records = []

    class BlockingAudit:
        def log_event(self, event_type, data):
            records.append(event_type)
            if event_type != "pairing.revoked":
                started.set()
                assert release.wait(5)

    instance = controller(store, listener, audit=BlockingAudit(), timeout=1)
    enable = asyncio.create_task(instance.enable(
        {"enabled": True, "owner_authenticated": True}, claim(),
    ))
    try:
        await wait_for_thread(started)
        assert (await instance.revoke()).state == "disabled"
        release.set()
        assert (await enable).state != "enabled"
        assert "pairing.enable_authorized" in records
        assert "pairing.enabled" not in records
        assert "save-start" not in store.events
        assert not listener.enabled
    finally:
        release.set()


@pytest.mark.asyncio
async def test_denied_or_failed_audit_does_not_save_or_start():
    for verifier, audit in [(Verifier("absent"), None), (Verifier(), "fail")]:
        store = Store()
        listener = Listener(store.events)
        instance = controller(store, listener,
                              audit=Audit(store.events, fail=audit == "fail"),
                              verifier=verifier)
        result = await instance.enable({"enabled": True, "owner_authenticated": True}, claim())
        assert result.state in {"owner_auth_required", "audit_unavailable"}
        assert "save-start" not in store.events
        assert not listener.enabled
        assert "private data" not in repr(result)


@pytest.mark.asyncio
async def test_claim_must_be_derived_from_the_same_request_parameters():
    store = Store()
    listener = Listener(store.events)
    instance = controller(store, listener)
    result = await instance.enable({"enabled": True, "owner_authenticated": False}, claim())
    assert result.state == "owner_auth_invalid"
    assert not store.events


@pytest.mark.asyncio
async def test_revoke_invalidates_immediately_and_serializes_after_late_save():
    store = Store()
    store.release.clear()
    listener = Listener(store.events)
    instance = controller(store, listener)
    enable = asyncio.create_task(instance.enable({"enabled": True, "owner_authenticated": True}, claim()))
    await wait_for_thread(store.entered)
    revoke = await instance.revoke()
    assert revoke.state == "disabled" and revoke.audit == "store_unavailable"
    assert "invalidate" in store.events and "revoke" not in store.events
    assert (await instance.enable({"enabled": True, "owner_authenticated": True}, claim())).state == "busy"
    store.release.set()
    assert (await enable).state != "enabled"
    for _ in range(200):
        if "revoke" in store.events:
            break
        await asyncio.sleep(0.005)
    assert store.events.index("save-end") < store.events.index("revoke")
    assert not listener.enabled


@pytest.mark.asyncio
async def test_cancelled_save_is_followed_by_durable_revocation():
    store = Store()
    store.release.clear()
    listener = Listener(store.events)
    instance = controller(store, listener, timeout=1)
    enable = asyncio.create_task(instance.enable({"enabled": True, "owner_authenticated": True}, claim()))
    await wait_for_thread(store.entered)
    enable.cancel()
    with pytest.raises(asyncio.CancelledError):
        await enable
    assert "invalidate" in store.events
    assert (await instance.enable({"enabled": True, "owner_authenticated": True}, claim())).state == "busy"
    store.release.set()
    for _ in range(200):
        if "revoke" in store.events:
            break
        await asyncio.sleep(0.005)
    assert store.events.index("save-end") < store.events.index("revoke")
    assert not listener.enabled


@pytest.mark.asyncio
async def test_cancelled_revoke_does_not_cancel_queued_tombstone():
    store = Store()
    store.release.clear()
    listener = Listener(store.events)
    instance = controller(store, listener, timeout=1)
    enable = asyncio.create_task(instance.enable({"enabled": True, "owner_authenticated": True}, claim()))
    await wait_for_thread(store.entered)
    revoke = asyncio.create_task(instance.revoke())
    await asyncio.sleep(0)
    revoke.cancel()
    with pytest.raises(asyncio.CancelledError):
        await revoke
    assert "invalidate" in store.events
    assert (await instance.enable({"enabled": True, "owner_authenticated": True}, claim())).state == "busy"
    store.release.set()
    assert (await enable).state != "enabled"
    for _ in range(200):
        if "revoke" in store.events:
            break
        await asyncio.sleep(0.005)
    assert store.events.index("save-end") < store.events.index("revoke")
    assert not listener.enabled


@pytest.mark.asyncio
async def test_slow_audit_cannot_cause_unbounded_enable_workers():
    store = Store()
    listener = Listener(store.events)
    started = threading.Event()
    release = threading.Event()

    class SlowAudit:
        def log_event(self, event_type, data):
            started.set()
            assert release.wait(5)

    instance = controller(store, listener, audit=SlowAudit())
    first = asyncio.create_task(instance.enable({"enabled": True, "owner_authenticated": True}, claim()))
    await wait_for_thread(started)
    assert (await first).state == "audit_unavailable"
    assert (await instance.enable({"enabled": True, "owner_authenticated": True}, claim())).state == "busy"
    release.set()


@pytest.mark.asyncio
async def test_repeated_revoke_coalesces_a_stalled_listener_drain():
    store = Store()
    listener = Listener(store.events)
    started = asyncio.Event()
    release = asyncio.Event()
    drains = 0

    async def slow_drain():
        nonlocal drains
        drains += 1
        started.set()
        await release.wait()

    listener.drain = slow_drain
    instance = controller(store, listener)
    try:
        await instance.revoke()
        await started.wait()
        for _ in range(5):
            await instance.revoke()
        assert drains == 1
    finally:
        release.set()


@pytest.mark.asyncio
async def test_timed_out_start_prevents_another_start_until_actual_completion():
    store = Store()
    listener = Listener(store.events)
    listener.release.clear()
    instance = controller(store, listener)
    try:
        result = await instance.enable({"enabled": True, "owner_authenticated": True}, claim())
        assert result.state == "listener_unavailable"
        for _ in range(200):
            if "revoke" in store.events:
                break
            await asyncio.sleep(0.005)
        for _ in range(3):
            result = await instance.enable(
                {"enabled": True, "owner_authenticated": True}, claim(),
            )
            assert result.state == "busy"
            await instance.revoke()
        assert store.events.count("listener-start") == 1
        listener.release.set()
        for _ in range(200):
            result = await instance.enable(
                {"enabled": True, "owner_authenticated": True}, claim(),
            )
            if result.state == "enabled":
                break
            assert result.state == "busy"
            await asyncio.sleep(0.005)
        assert result.state == "enabled"
    finally:
        listener.release.set()


@pytest.mark.asyncio
async def test_enable_waits_for_actual_prior_listener_drain_completion():
    store = Store()
    listener = Listener(store.events)
    entered = asyncio.Event()
    release = asyncio.Event()

    async def slow_drain():
        entered.set()
        await release.wait()

    listener.drain = slow_drain
    instance = controller(store, listener)
    try:
        assert (await instance.revoke()).state == "disabled"
        await entered.wait()
        result = await instance.enable({"enabled": True, "owner_authenticated": True}, claim())
        assert result.state == "busy"
        assert "listener-start" not in store.events
        release.set()
        for _ in range(200):
            result = await instance.enable(
                {"enabled": True, "owner_authenticated": True}, claim(),
            )
            if result.state == "enabled":
                break
            assert result.state == "busy"
            await asyncio.sleep(0.005)
        assert result.state == "enabled"
    finally:
        release.set()


@pytest.mark.asyncio
async def test_revoke_fences_listener_startup_and_never_reactivates():
    store = Store()
    listener = Listener(store.events)
    listener.release.clear()
    instance = controller(store, listener)
    enable = asyncio.create_task(instance.enable({"enabled": True, "owner_authenticated": True}, claim()))
    await listener.entered.wait()
    assert (await instance.revoke()).state == "disabled"
    assert not listener.enabled
    listener.release.set()
    assert (await enable).state != "enabled"
    assert not listener.enabled


@pytest.mark.asyncio
async def test_failed_save_and_failed_tombstone_never_permit_reenable():
    class BrokenStore(Store):
        def save(self, token):
            self.events.append("partial-save")
            raise OSError("private fixture contents")

        def revoke(self):
            self.events.append("revoke")
            raise OSError("private fixture contents")

    store = BrokenStore()
    listener = Listener(store.events)
    instance = controller(store, listener)
    result = await instance.enable({"enabled": True, "owner_authenticated": True}, claim())
    assert result.state == "store_unavailable"
    for _ in range(200):
        if "revoke" in store.events:
            break
        await asyncio.sleep(0.005)
    assert "revoke" in store.events
    assert (await instance.enable({"enabled": True, "owner_authenticated": True},
                                  claim())).state == "busy"
    assert "private fixture contents" not in repr(result)
    assert not listener.enabled


@pytest.mark.asyncio
async def test_listener_start_failure_invalidates_and_revokes_saved_token():
    store = Store()
    listener = Listener(store.events)

    async def fail_start(token):
        raise RuntimeError("private fixture contents")

    listener.enable = fail_start
    instance = controller(store, listener)
    result = await instance.enable({"enabled": True, "owner_authenticated": True}, claim())
    assert result.state == "listener_unavailable"
    for _ in range(200):
        if "revoke" in store.events:
            break
        await asyncio.sleep(0.005)
    assert "invalidate" in store.events and "revoke" in store.events
    assert "private fixture contents" not in repr(result)
    assert not listener.enabled
