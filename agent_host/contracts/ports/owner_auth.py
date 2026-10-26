"""D-01 owner authentication, replaceable behind one port (A-12).

Phases 0–7 trust the literal True claim on the authenticated IPC connection.
Card answers additionally require that card's owning connection. This asserted
mode is not cryptographic proof of biometrics; P8 supplies signed verification.
Handlers construct a claim here rather than reading owner-auth params directly.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Final, Literal, Protocol

from agent_host.contracts.types.ipc_errors import ErrorReason

OwnerAuthMode = Literal["asserted", "signed"]
OwnerAuthState = Literal["verified", "absent", "invalid"]
OWNER_AUTH_PARAM: Final = "owner_authenticated"
OWNER_AUTH_ENVELOPE_PARAM: Final = "owner_auth"


@dataclass(frozen=True)
class OwnerAuthClaim:
    """Authentication offered by a UI request, never a tool or model argument."""

    connection_id: str
    asserted: object | None
    envelope: Mapping[str, object] | None = None

    @classmethod
    def from_params(cls, connection_id: str, params: Mapping[str, object]) -> OwnerAuthClaim:
        raw = params.get(OWNER_AUTH_ENVELOPE_PARAM)
        return cls(connection_id, params.get(OWNER_AUTH_PARAM),
                   envelope=raw if isinstance(raw, Mapping) else None)


@dataclass(frozen=True)
class OwnerAuthResult:
    state: OwnerAuthState
    mode: OwnerAuthMode
    detail: str = ""  # Diagnostic metadata only; never raw claim/signature content.
    reason: ErrorReason | None = None
    key_fp: str | None = None
    message: str = ""

    @property
    def verified(self) -> bool:
        return self.state == "verified"

    def audit_fields(self) -> dict[str, object]:
        return {"owner_authenticated": self.verified,
                "owner_auth_via": self.mode if self.verified else None,
                "owner_key_fp": self.key_fp if self.verified else None}


def verify_asserted_claim(claim: object | None) -> OwnerAuthResult:
    if claim is True:
        return OwnerAuthResult("verified", "asserted")
    if claim is None or claim is False:
        return OwnerAuthResult("absent", "asserted")
    return OwnerAuthResult("invalid", "asserted", detail=f"claim type {type(claim).__name__}")


def owner_auth_error_reason(result: OwnerAuthResult) -> ErrorReason | None:
    if result.state == "verified":
        return None
    if result.reason is not None:
        return result.reason
    return "owner_auth_required" if result.state == "absent" else "owner_auth_invalid"


class OwnerAuthVerifier(Protocol):
    @property
    def mode(self) -> OwnerAuthMode: ...

    def verify(self, method: str, params: Mapping[str, object],
               claim: OwnerAuthClaim) -> OwnerAuthResult:
        """Verify exactly this method and params. Must not raise."""
        ...
