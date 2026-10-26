"""Live-process pairing control; deliberately does not restore on startup.

Composition must provide one authoritative listener and decide durable startup
policy. A completed write alone is not authority to restore a listener.
"""

from __future__ import annotations

import asyncio
import secrets
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Literal

from agent_host.contracts.ports.audit import AuditPort
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim,
    OwnerAuthVerifier,
    owner_auth_error_reason,
)
from agent_host.contracts.ports.pairing import PairingCredentialPort, PairingListenerPort

PairingResultState = Literal[
    "enabled", "disabled", "busy", "owner_auth_required", "owner_auth_invalid",
    "audit_unavailable", "store_unavailable", "listener_unavailable", "invalid_params",
]


@dataclass(frozen=True)
class PairingResult:
    state: PairingResultState
    token: str | None = field(default=None, repr=False)
    audit: Literal["ok", "store_unavailable"] = "ok"


class PairingController:
    """Coordinate a listener and its sealed credential within one process.

    Caller must enforce authenticated local-owner realm before entering this
    service. No restart policy, remote RPC, or global process ownership is
    inferred here. Listener adapters must honor PairingListenerPort's fence.
    """

    def __init__(self, store: PairingCredentialPort, listener: PairingListenerPort,
                 audit: AuditPort, verifier: OwnerAuthVerifier, *, timeout: float = 1.0) -> None:
        if timeout <= 0:
            raise ValueError("timeout must be positive")
        self._store = store
        self._listener = listener
        self._audit = audit
        self._verifier = verifier
        self._timeout = timeout
        self._generation = 0
        self._enabling = False
        self._enabled = False
        self._uncertain = False
        self._disk_tail: asyncio.Task[None] | None = None
        self._revocation: asyncio.Task[None] | None = None
        self._enable_audit: asyncio.Task[None] | None = None
        self._revoke_audit: asyncio.Task[None] | None = None
        self._start_task: asyncio.Task[None] | None = None
        self._drain_task: asyncio.Task[None] | None = None
        self._drain_again = False
        self._background: set[asyncio.Task[object]] = set()

    def _keep(self, task: asyncio.Task[object]) -> None:
        self._background.add(task)

        def finished(done: asyncio.Task[object]) -> None:
            self._background.discard(done)
            if not done.cancelled():
                done.exception()  # consume failures without exposing exception text

        task.add_done_callback(finished)

    def _disk_write(self, revoke: bool, token: str | None = None) -> asyncio.Task[None]:
        previous = self._disk_tail

        async def write() -> None:
            if previous is not None:
                try:
                    await asyncio.shield(previous)
                except Exception:
                    pass  # A tombstone must still be attempted after a failed save.
            if revoke:
                await asyncio.to_thread(self._store.revoke)
            else:
                assert token is not None
                await asyncio.to_thread(self._store.save, token)

        task = asyncio.create_task(write())
        self._disk_tail = task
        self._keep(task)  # type: ignore[arg-type]
        return task

    async def _bounded(self, task: asyncio.Task[object]) -> bool:
        try:
            await asyncio.wait_for(asyncio.shield(task), timeout=self._timeout)
            return True
        except Exception:
            return False

    def _queue_revoke(self) -> asyncio.Task[None]:
        if self._revocation is not None and not self._revocation.done():
            return self._revocation
        self._uncertain = True
        task = self._disk_write(True)
        self._revocation = task

        def finished(done: asyncio.Task[None]) -> None:
            if self._revocation is done and self._disk_tail is done:
                self._uncertain = done.cancelled() or done.exception() is not None

        task.add_done_callback(finished)
        return task

    def _invalidate(self) -> None:
        self._generation += 1
        self._enabled = False
        self._listener.invalidate_now()
        self._drain_again = True
        if self._drain_task is None or self._drain_task.done():
            async def drain() -> None:
                while self._drain_again:
                    self._drain_again = False
                    await self._listener.drain()

            self._drain_task = asyncio.create_task(drain())
            self._keep(self._drain_task)  # type: ignore[arg-type]

    async def enable(self, params: Mapping[str, object], claim: OwnerAuthClaim) -> PairingResult:
        if params.get("enabled") is not True:
            return PairingResult("invalid_params")
        if self._drain_task is not None and self._drain_task.done():
            if self._drain_task.cancelled() or self._drain_task.exception() is not None:
                return PairingResult("listener_unavailable")
        if (self._enabling or self._enabled or self._uncertain or
                (self._start_task is not None and not self._start_task.done()) or
                (self._drain_task is not None and not self._drain_task.done()) or
                (self._enable_audit is not None and not self._enable_audit.done())):
            return PairingResult("busy")
        self._enabling = True
        generation = self._generation
        save_started = False
        try:
            derived = OwnerAuthClaim.from_params(claim.connection_id, params)
            if claim.asserted is not derived.asserted or claim.envelope is not derived.envelope:
                return PairingResult("owner_auth_invalid")
            try:
                auth = self._verifier.verify("pairing.set_enabled", params, claim)
            except Exception:
                return PairingResult("owner_auth_invalid")
            if not auth.verified:
                reason = owner_auth_error_reason(auth)
                return PairingResult("owner_auth_required" if reason == "owner_auth_required"
                                     else "owner_auth_invalid")
            audit = asyncio.create_task(asyncio.to_thread(
                self._audit.log_event, "pairing.enable_authorized", auth.audit_fields(),
            ))
            self._enable_audit = audit
            self._keep(audit)  # type: ignore[arg-type]
            if not await self._bounded(audit):  # type: ignore[arg-type]
                return PairingResult("audit_unavailable")
            if generation != self._generation:
                return PairingResult("busy")
            token = secrets.token_urlsafe(32)
            save_started = True
            save = self._disk_write(False, token)
            if not await self._bounded(save):  # type: ignore[arg-type]
                self._invalidate()
                self._queue_revoke()
                return PairingResult("store_unavailable")
            if generation != self._generation:
                return PairingResult("busy")
            start = asyncio.create_task(self._listener.enable(token))
            self._start_task = start
            self._keep(start)  # type: ignore[arg-type]
            if not await self._bounded(start):  # type: ignore[arg-type]
                self._invalidate()
                self._queue_revoke()
                return PairingResult("listener_unavailable")
            if generation != self._generation:
                return PairingResult("busy")
            self._enabled = True
            return PairingResult("enabled", token)
        except asyncio.CancelledError:
            if save_started:
                self._invalidate()
                self._queue_revoke()
            raise
        finally:
            self._enabling = False

    async def revoke(self) -> PairingResult:
        self._invalidate()
        tombstone = self._queue_revoke()
        audit = self._revoke_audit
        if audit is None or audit.done():
            audit = asyncio.create_task(asyncio.to_thread(
                self._audit.log_event, "pairing.revoked", {},
            ))
            self._revoke_audit = audit
            self._keep(audit)  # type: ignore[arg-type]
        saved, audited = await asyncio.gather(
            self._bounded(tombstone), self._bounded(audit),  # type: ignore[arg-type]
        )
        return PairingResult("disabled", audit="ok" if saved and audited else "store_unavailable")
