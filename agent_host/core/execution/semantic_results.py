"""Validated semantic result reuse (Session 7, spec §14; ADR-0007).

A semantic intermediate result (a classification of one value under a taxonomy, an extraction
from one source version under a schema, a judgment over a group) is reused only when its exact
contract matches: operation and prompt version, model and generation configuration (including
the provider's reported snapshot, so alias drift misses), exact input hashes, the contextual
hash (taxonomy, definitions, instructions), scope, and, for group results, the group's
membership. Similarity never authorizes reuse. A request to reconsider, verify independently,
generate alternatives or run Best-of-N bypasses reuse. Reuse is enabled per task family.

Costs are kept apart: first build (``record``), reuse (free of model calls, counted), and
invalidation; nothing is precomputed.
"""

from __future__ import annotations

import json
import secrets
import time
from collections.abc import Callable, Sequence
from dataclasses import dataclass, field, replace
from typing import Final

from agent_host.contracts.ports.memory_arch import DependencyStorePort, SemanticResultStorePort
from agent_host.contracts.types.memory_arch import (
    Dependency, DependencyKind, DependencyManifest, ModelConfig, SemanticResult,
    ValidationStatus, canonical_digest, readable_scopes,
)

OWNER_KIND: Final = "result"


@dataclass(frozen=True)
class Contract:
    key: str
    operation: str
    operation_version: str
    model: ModelConfig
    input_hashes: tuple[str, ...]
    context_hash: str
    scope: str
    group_key: str
    dependencies: tuple[Dependency, ...]
    complete: bool


@dataclass
class ReuseStats:
    reused: int = 0
    misses: int = 0
    bypassed: int = 0
    disabled: int = 0
    recorded: int = 0
    invalidated: int = 0
    reasons: dict[str, int] = field(default_factory=dict)

    def note(self, reason: str) -> None:
        self.reasons[reason] = self.reasons.get(reason, 0) + 1


class SemanticResultService:
    def __init__(self, store: SemanticResultStorePort, deps: DependencyStorePort, *,
                 family_enabled: Callable[[str], bool] = lambda _family: False,
                 clock_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000) -> None:
        self._store, self._deps = store, deps
        self._enabled, self._clock = family_enabled, clock_ms
        self.stats = ReuseStats()

    @staticmethod
    def contract(*, operation: str, operation_version: str, model: ModelConfig,
                 inputs: Sequence[str], context: str, scope: str,
                 group_members: Sequence[str] | None = None, group_id: str = "",
                 absence_claim: bool = False, source_ids: Sequence[str] = (),
                 complete: bool = True) -> Contract:
        input_hashes = tuple(canonical_digest(i) for i in inputs)
        context_hash = canonical_digest(context)
        deps = [Dependency(DependencyKind.CONTEXTUAL, f"taxonomy:{context_hash}", context_hash),
                Dependency(DependencyKind.MODEL, f"model:{model.model}", model.fingerprint()),
                Dependency(DependencyKind.AUTHORIZATION, f"scope:{scope}", scope),
                Dependency(DependencyKind.TOOL, f"operation:{operation}", operation_version)]
        deps += [Dependency(DependencyKind.POSITIVE, f"source:{sid}", "*") for sid in source_ids]
        group_key = ""
        if group_members is not None:
            membership = canonical_digest(sorted(canonical_digest(m) for m in group_members))
            group_key = f"{group_id or 'group'}:{membership}"
            deps.append(Dependency(DependencyKind.NEGATIVE if absence_claim
                                   else DependencyKind.MEMBERSHIP,
                                   f"group:{group_id or 'group'}", membership))
        if not complete:
            deps.append(Dependency(DependencyKind.MEMBERSHIP, f"scope-any:{scope}", "*",
                                   "dependency list not proven complete"))
        key = canonical_digest([operation, operation_version, model.fingerprint(),
                                list(input_hashes), context_hash, scope, group_key])
        return Contract(key, operation, operation_version, model, input_hashes, context_hash,
                        scope, group_key, tuple(deps), complete)

    def lookup(self, contract: Contract, *, family: str, independent: bool = False
               ) -> tuple[bytes | None, str]:
        """``(payload, reason)``. Reasons: reused, independent_requested, family_disabled,
        miss, not_validated."""
        if independent:
            self.stats.bypassed += 1
            self.stats.note("independent_requested")
            return None, "independent_requested"
        if not self._enabled(family):
            self.stats.disabled += 1
            self.stats.note("family_disabled")
            return None, "family_disabled"
        found = self._store.find_by_contract(contract.key,
                                             scopes=readable_scopes(contract.scope))
        for result, payload in found:
            if result.scope != contract.scope:
                continue          # a result is reused only in the scope that produced it
            if result.validation != ValidationStatus.VALIDATED:
                self.stats.note("not_validated")
                continue
            if result.model.fingerprint() != contract.model.fingerprint() or \
                    result.input_hashes != contract.input_hashes or \
                    result.context_hash != contract.context_hash or \
                    result.group_key != contract.group_key:
                self.stats.note("contract_mismatch")
                continue              # belt and braces: the key matched but a field didn't
            self.stats.reused += 1
            self.stats.note("reused")
            return payload, "reused"
        self.stats.misses += 1
        self.stats.note("miss")
        return None, "miss"

    def record(self, contract: Contract, payload: bytes, *, family: str,
               validated: bool, cost_usd: str = "0") -> SemanticResult:
        result = SemanticResult(
            result_id=f"sr-{secrets.token_hex(10)}", operation=contract.operation,
            operation_version=contract.operation_version, model=contract.model,
            input_hashes=contract.input_hashes, context_hash=contract.context_hash,
            scope=contract.scope, group_key=contract.group_key,
            dependencies=DependencyManifest(contract.dependencies, complete=contract.complete),
            result_ref="self", created_ms=self._clock(),
            validation=ValidationStatus.VALIDATED if validated else ValidationStatus.UNVALIDATED,
            cost_usd=cost_usd, task_family=family)
        self._store.put_result(result, contract.key, payload)
        self._deps.set_dependencies(OWNER_KIND, result.result_id, list(contract.dependencies))
        self.stats.recorded += 1
        return result

    def invalidate_result(self, result_id: str) -> bool:
        result = self._store.get_result(result_id)
        if result is None or result.validation == ValidationStatus.INVALIDATED:
            return False
        self._store.update_result(replace(result, validation=ValidationStatus.INVALIDATED))
        self.stats.invalidated += 1
        return True


def label_payload(label: str) -> bytes:
    return json.dumps({"label": label}, ensure_ascii=False).encode("utf-8")


def payload_label(payload: bytes) -> str | None:
    try:
        value = json.loads(payload)
    except ValueError:
        return None
    label = value.get("label") if isinstance(value, dict) else None
    return label if isinstance(label, str) else None
