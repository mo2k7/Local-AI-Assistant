"""Credential storage boundary for owner-controlled iOS pairing."""

from dataclasses import dataclass, field
from typing import Protocol

from agent_host.contracts.types.store_state import StoreState


@dataclass(frozen=True)
class PairingCredential:
    state: StoreState
    token: str | None = field(default=None, repr=False)


class PairingCredentialPort(Protocol):
    def load(self) -> PairingCredential: ...
    def save(self, token: str) -> None: ...
    def revoke(self) -> None: ...


class PairingListenerPort(Protocol):
    """One event-loop-owned listener, with revocation fenced before returning.

    After invalidate_now, no prior enable may make a listener or client
    authoritative, even if its asynchronous startup completes later. This
    contract must be implemented at the listener, not by cancelling startup.
    """

    async def enable(self, token: str) -> None: ...

    def invalidate_now(self) -> None: ...

    async def drain(self) -> None: ...
