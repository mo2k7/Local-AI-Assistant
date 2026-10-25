"""D-01 phases 0–7: the existing T0 asserted trust behind its replacement port."""

from collections.abc import Mapping

from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim,
    OwnerAuthMode,
    OwnerAuthResult,
    verify_asserted_claim,
)


class AssertedOwnerAuth:
    @property
    def mode(self) -> OwnerAuthMode:
        return "asserted"

    def verify(self, method: str, params: Mapping[str, object],
               claim: OwnerAuthClaim) -> OwnerAuthResult:
        return verify_asserted_claim(claim.asserted)
