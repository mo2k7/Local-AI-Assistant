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
