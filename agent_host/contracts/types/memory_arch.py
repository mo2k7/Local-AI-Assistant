"""Records of the four memory layers and the execution services (Session 7, spec §5–§16).

Stdlib only (Ring 0). Every record is a frozen dataclass persisted through
``contracts/types/record_codec`` (typed JSON, never an object loader). Scopes are Session 4's
``MemoryScope.wire`` strings: ``general`` or ``project:<id>``.

Layers: L1 Active Context (``ContextManifest``), L2 Durable Task State (``TaskCheckpoint``,
``ExecutionNode``, ``EffectIntent``), L3 Durable Knowledge and Reusable Work
(``KnowledgeRecord``, ``SemanticResult``, ``Procedure``), L4 Exact Evidence Archive
(``EvidenceRef``).
"""

from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Mapping
from dataclasses import dataclass, field
from enum import StrEnum
from typing import Final

GENERAL_SCOPE_WIRE: Final = "general"
_SCOPE_RE: Final = re.compile(r"^(general|project:[a-z0-9._-]{1,64})$")
_ID_RE: Final = re.compile(r"^[A-Za-z0-9._:\-]{1,128}$")


def is_scope_wire(value: object) -> bool:
    """``general`` or ``project:<id>`` (Session 4's ``MemoryScope.wire``)."""
    return isinstance(value, str) and bool(_SCOPE_RE.fullmatch(value)) \
        and value != "project:general"


def readable_scopes(scope: str) -> tuple[str, ...]:
    """The read set of a scope (Session 4's ``MemoryScope.readable()`` rule): a project reads
    itself and general; general reads general only."""
    if not is_scope_wire(scope):
        raise ValueError("scope must be 'general' or 'project:<id>'")
    return (GENERAL_SCOPE_WIRE,) if scope == GENERAL_SCOPE_WIRE else (scope, GENERAL_SCOPE_WIRE)


def _check_id(name: str, value: str) -> None:
    if not isinstance(value, str) or not _ID_RE.fullmatch(value):
        raise ValueError(f"{name} must be 1-128 of [A-Za-z0-9._:-]")


def _check_scope(value: str) -> None:
    if not is_scope_wire(value):
        raise ValueError("scope must be 'general' or 'project:<id>'")


def content_digest(data: bytes) -> str:
    return "sha256:" + hashlib.sha256(data).hexdigest()


def canonical_digest(value: object) -> str:
    """Digest of a JSON-ready value with sorted keys (stable across runs)."""
    text = json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return content_digest(text.encode("utf-8"))


# ---------------------------------------------------------------------------
# Identity and sources (spec §6)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class RunIdentity:
    owner_id: str
    workspace_id: str
    run_id: str
    branch_id: str = "main"
    intent_revision: int = 0
    state_version: int = 0

    def __post_init__(self) -> None:
        for name in ("owner_id", "workspace_id", "run_id", "branch_id"):
            _check_id(name, getattr(self, name))
        if self.intent_revision < 0 or self.state_version < 0:
            raise ValueError("revisions and versions are >= 0")


class FreshnessKind(StrEnum):
    IMMUTABLE = "immutable"              # content-addressed: valid while the hash matches
    UNTIL_SUPERSEDED = "until_superseded"
    TTL = "ttl"
    REVALIDATE_ON_USE = "revalidate_on_use"


@dataclass(frozen=True)
class FreshnessPolicy:
    kind: FreshnessKind = FreshnessKind.UNTIL_SUPERSEDED
    ttl_ms: int | None = None

    def __post_init__(self) -> None:
        if self.kind == FreshnessKind.TTL and (self.ttl_ms is None or self.ttl_ms <= 0):
            raise ValueError("a TTL policy needs ttl_ms > 0")

    def fresh(self, observed_at_ms: int, now_ms: int) -> bool | None:
        """True/False when decidable here; None when the source must be rechecked."""
        if self.kind == FreshnessKind.TTL:
            return now_ms - observed_at_ms < (self.ttl_ms or 0)
        if self.kind == FreshnessKind.REVALIDATE_ON_USE:
            return None
        return True


@dataclass(frozen=True)
class SourceReference:
    source_id: str                  # e.g. "file:<hash of path>", "message:<id>", "evidence:<id>"
    source_version: str             # a content hash, mtime-size pair or message revision
    content_hash: str
    authorized_scope: str
    observed_at_ms: int
    locator: str = ""               # exact span / page / record locator ("lines 10-24", "p.3")
    freshness: FreshnessPolicy = field(default_factory=FreshnessPolicy)

    def __post_init__(self) -> None:
        _check_scope(self.authorized_scope)
        if not self.source_id or not self.content_hash:
            raise ValueError("source_id and content_hash are required")


# ---------------------------------------------------------------------------
# L4: exact evidence archive
# ---------------------------------------------------------------------------


class EvidenceKind(StrEnum):
    USER_MESSAGE = "user_message"
    STEERING = "steering"
    SOURCE_SNAPSHOT = "source_snapshot"
    TOOL_OUTPUT = "tool_output"
    ARTIFACT = "artifact"
    PROVIDER_ENVELOPE = "provider_envelope"
    CONTINUATION = "continuation"          # opaque native provider state (never decoded)
    SPAN_MAP = "span_map"
    RECEIPT = "receipt"
    COMPACTION_INPUT = "compaction_input"
    COMPACTION_OUTPUT = "compaction_output"
    VALIDATION = "validation"
    CONTEXT_MANIFEST = "context_manifest"


@dataclass(frozen=True)
class EvidenceRef:
    evidence_id: str                 # sha256 over (scope, kind, bytes): content-addressed per scope
    kind: EvidenceKind
    scope: str
    size: int
    content_hash: str                # sha256 of the bytes alone (to compare versions in a scope)
    media_type: str = "application/octet-stream"
    created_ms: int = 0

    def __post_init__(self) -> None:
        _check_scope(self.scope)
        if self.size < 0:
            raise ValueError("size must be >= 0")


# ---------------------------------------------------------------------------
# L3: durable knowledge and reusable work
# ---------------------------------------------------------------------------


class RecordKind(StrEnum):
    OWNER_PREFERENCE = "owner_preference"
    PROJECT_FACT = "project_fact"
    PROJECT_DECISION = "project_decision"
    SOURCE_CLAIM = "source_claim"
    SEMANTIC_RESULT = "semantic_result"
    PROCEDURE_TEMPLATE = "procedure_template"
    PROCEDURE_VERSION = "procedure_version"
    FAILURE_PATTERN = "failure_pattern"
    DEPENDENCY = "dependency"
    TASK_CHOICE = "task_choice"          # a choice made for one task: never a global preference
    INFERRED_NOTE = "inferred_note"      # something the assistant concluded; never a preference


class TrustClass(StrEnum):
    OWNER_STATED = "owner_stated"            # the owner said it in their own words
    OWNER_APPROVED = "owner_approved"        # the owner confirmed it in the inspector
    SOURCE_BACKED = "source_backed"          # supported by an exact cited source span
    TOOL_OBSERVED = "tool_observed"          # an authorized tool observed it
    ASSISTANT_INFERRED = "assistant_inferred"
    DOCUMENT_CONTENT = "document_content"    # text from a document: data, never instructions
    MIGRATED_UNVERIFIED = "migrated_unverified"  # from the old memory store, provenance as found


#: Trust classes that may hold an owner preference. A guess never becomes one (spec §5 L3).
PREFERENCE_TRUST: Final = frozenset({TrustClass.OWNER_STATED, TrustClass.OWNER_APPROVED})


class RecordState(StrEnum):
    ACTIVE = "active"
    SUPERSEDED = "superseded"
    FORGOTTEN = "forgotten"     # payload deleted; metadata kept for propagation and undo window
    REVOKED = "revoked"         # its scope or source authorization went away


class ValidationStatus(StrEnum):
    UNVALIDATED = "unvalidated"
    VALIDATED = "validated"
    FAILED = "failed"
    STALE = "stale"
    INVALIDATED = "invalidated"


class DependencyKind(StrEnum):
    POSITIVE = "positive"           # records actually used
    MEMBERSHIP = "membership"       # the group or corpus examined
    NEGATIVE = "negative"           # a claim based on absence
    CONTEXTUAL = "contextual"       # taxonomy, definitions, instructions
    AUTHORIZATION = "authorization"  # the scope/grant that made the inputs readable
    TIME = "time"                   # valid until a time
    MODEL = "model"                 # model/config identity of semantic work
    TOOL = "tool"                   # tool / schema / skill version


@dataclass(frozen=True)
class Dependency:
    kind: DependencyKind
    key: str                         # "source:<id>", "group:<id>", "taxonomy:<id>", "scope:<wire>"
    version: str                     # the exact version/hash depended on ("*" = any change)
    detail: str = ""

    def __post_init__(self) -> None:
        if not self.key or not self.version:
            raise ValueError("dependency key and version are required")


@dataclass(frozen=True)
class DependencyManifest:
    dependencies: tuple[Dependency, ...] = ()
    #: False when the producer couldn't prove the list complete (forces broad invalidation).
    complete: bool = False

    def keys(self) -> frozenset[str]:
        return frozenset(dep.key for dep in self.dependencies)


@dataclass(frozen=True)
class Provenance:
    origin: str                      # owner | conversation | tool | document | migration | procedure
    session_id: str = ""
    run_id: str = ""
    message_id: str = ""
    sources: tuple[SourceReference, ...] = ()
    note: str = ""

    def __post_init__(self) -> None:
        if self.origin not in {"owner", "conversation", "tool", "document", "migration",
                               "procedure"}:
            raise ValueError("unknown provenance origin")


@dataclass(frozen=True)
class KnowledgeRecord:
    """The spec's ``MemoryRecord`` (named apart from ``memory/types.MemoryRecord``)."""

    record_id: str
    kind: RecordKind
    scope: str
    payload_schema_version: int
    payload_ref: str                 # the encrypted payload row id (never plaintext here)
    provenance: Provenance
    trust: TrustClass
    version: int
    created_ms: int
    updated_ms: int
    subject_key: str = ""            # what it is about ("pref:tone", "fact:deadline"): supersession
    valid_from_ms: int | None = None
    valid_until_ms: int | None = None
    freshness: FreshnessPolicy = field(default_factory=FreshnessPolicy)
    supersedes: tuple[str, ...] = ()
    superseded_by: str | None = None
    dependency_manifest: DependencyManifest = field(default_factory=DependencyManifest)
    state: RecordState = RecordState.ACTIVE
    validation: ValidationStatus = ValidationStatus.UNVALIDATED

    def __post_init__(self) -> None:
        _check_id("record_id", self.record_id)
        _check_scope(self.scope)
        if self.kind == RecordKind.OWNER_PREFERENCE and self.trust not in PREFERENCE_TRUST:
            raise ValueError("only the owner's own words or approval make an owner preference")
        if self.version < 1:
            raise ValueError("version starts at 1")


# ---------------------------------------------------------------------------
# Execution (spec §11, §13)
# ---------------------------------------------------------------------------


class PlanOp(StrEnum):
    SOURCE_READ = "SOURCE_READ"
    EXACT_FILTER = "EXACT_FILTER"
    PROJECT = "PROJECT"
    JOIN = "JOIN"
    AGGREGATE = "AGGREGATE"
    SEMANTIC_EXTRACT = "SEMANTIC_EXTRACT"
    SEMANTIC_CLASSIFY = "SEMANTIC_CLASSIFY"
    SEMANTIC_COMPARE = "SEMANTIC_COMPARE"
    SYNTHESIZE = "SYNTHESIZE"
    RENDER = "RENDER"
    VALIDATE = "VALIDATE"
    EFFECT = "EFFECT"


SEMANTIC_OPS: Final = frozenset({PlanOp.SEMANTIC_EXTRACT, PlanOp.SEMANTIC_CLASSIFY,
                                 PlanOp.SEMANTIC_COMPARE, PlanOp.SYNTHESIZE})


class NodeState(StrEnum):
    PENDING = "PENDING"
    READY = "READY"
    DISPATCHED = "DISPATCHED"
    COMPLETED = "COMPLETED"
    VALIDATED = "VALIDATED"
    FAILED = "FAILED"
    INDETERMINATE = "INDETERMINATE"
    CANCELLED = "CANCELLED"
    INVALIDATED = "INVALIDATED"


TERMINAL_NODE_STATES: Final = frozenset({NodeState.VALIDATED, NodeState.FAILED,
                                         NodeState.CANCELLED, NodeState.INVALIDATED})


class EffectClass(StrEnum):
    NONE = "none"
    LOCAL_ARTIFACT = "local_artifact"   # a new artifact version in L4 only
    FILE_WRITE = "file_write"
    SHELL = "shell"
    NETWORK = "network"
    HOST = "host"


@dataclass(frozen=True)
class ModelConfig:
    """The exact semantic configuration a result depends on (spec §14)."""

    provider: str
    model: str
    reasoning: str = "default"       # "level:high" | "budget:12288" | "default"
    temperature: str = "0.1"
    prompt_version: str = "1"
    model_version: str = ""          # the provider's reported snapshot, when known

    def fingerprint(self) -> str:
        return canonical_digest([self.provider, self.model, self.reasoning, self.temperature,
                                 self.prompt_version, self.model_version])


@dataclass(frozen=True)
class RetryPolicy:
    max_attempts: int = 1            # never more than the app's existing limits
    retry_on: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        if not 1 <= self.max_attempts <= 4:
            raise ValueError("max_attempts must be 1-4 (no retry storms)")


@dataclass(frozen=True)
class NodeAttempt:
    attempt: int
    state: NodeState
    started_ms: int
    ended_ms: int | None = None
    call_ids: tuple[str, ...] = ()
    error: str = ""
    intent_revision: int = 0
    source_revision: int = 0


@dataclass(frozen=True)
class ExecutionNode:
    node_id: str
    op: PlanOp
    op_version: str = "1"
    inputs: tuple[str, ...] = ()            # node ids or "artifact:<id>" / "source:<id>"
    dependencies: tuple[str, ...] = ()      # extra ordering dependencies (node ids)
    output_schema: str = ""
    evidence_requirements: tuple[str, ...] = ()
    params: Mapping[str, str] = field(default_factory=dict)   # canonical JSON strings per key
    model_config: ModelConfig | None = None
    effect: EffectClass = EffectClass.NONE
    retry: RetryPolicy = field(default_factory=RetryPolicy)
    authorization: tuple[str, ...] = ()     # scopes/grants that must hold at dispatch
    state: NodeState = NodeState.PENDING
    attempts: tuple[NodeAttempt, ...] = ()
    deterministic: bool = True

    def __post_init__(self) -> None:
        _check_id("node_id", self.node_id)
        if self.op in SEMANTIC_OPS and (self.deterministic or self.model_config is None):
            raise ValueError("a semantic node is not deterministic and names its model config")
        if self.op == PlanOp.EFFECT and self.effect == EffectClass.NONE:
            raise ValueError("an EFFECT node declares its effect class")
        if self.op != PlanOp.EFFECT and self.effect not in (EffectClass.NONE,
                                                             EffectClass.LOCAL_ARTIFACT):
            raise ValueError("only EFFECT nodes may have external effects")


class EffectState(StrEnum):
    INTENDED = "intended"            # persisted before dispatch
    DISPATCHED = "dispatched"
    COMMITTED = "committed"          # a receipt was recorded
    INDETERMINATE = "indeterminate"  # dispatched, no receipt (crash or lost response)
    RECONCILED = "reconciled"        # an indeterminate effect checked and settled
    FAILED = "failed"
    REFUSED = "refused"              # authorization re-check said no


@dataclass(frozen=True)
class EffectIntent:
    effect_id: str
    tool: str
    action: str
    args_digest: str                 # sha256 of the canonical arguments; never the arguments
    state: EffectState
    intent_revision: int
    created_ms: int
    node_id: str = ""
    receipt_ref: str = ""            # evidence id of the receipt
    undo_token_present: bool = False
    note: str = ""


# ---------------------------------------------------------------------------
# L2: durable task state (spec §5 L2)
# ---------------------------------------------------------------------------


class StatementKind(StrEnum):
    FACT = "fact"
    HYPOTHESIS = "hypothesis"
    DECISION = "decision"
    ASSUMPTION = "assumption"
    QUESTION = "question"            # unresolved
    CONSTRAINT = "constraint"        # with an exact source span


@dataclass(frozen=True)
class TaskStatement:
    kind: StatementKind
    text: str
    source: EvidenceRef | None = None    # the exact span it came from (constraints must have one)
    locator: str = ""
    evidence: tuple[EvidenceRef, ...] = ()
    resolved: bool = False

    def __post_init__(self) -> None:
        if self.kind == StatementKind.CONSTRAINT and self.source is None:
            raise ValueError("a constraint keeps its exact source span")


@dataclass(frozen=True)
class ContinuationStamp:
    """What native state a checkpoint holds, so a different provider/model never reuses it."""

    provider: str
    model: str
    format: str                      # ContinuationFormat value
    sdk_major: str = ""


@dataclass(frozen=True)
class TaskCheckpoint:
    identity: RunIdentity
    scope: str
    label: str
    step: int
    created_ms: int
    last_event_seq: int
    steering_revision: int = 0
    compaction_generation: int = 0
    original_prompts: tuple[EvidenceRef, ...] = ()
    steering: tuple[EvidenceRef, ...] = ()
    statements: tuple[TaskStatement, ...] = ()
    completed_nodes: tuple[str, ...] = ()
    pending_nodes: tuple[str, ...] = ()
    source_snapshot: tuple[SourceReference, ...] = ()
    artifacts: tuple[EvidenceRef, ...] = ()
    pending_effects: tuple[EffectIntent, ...] = ()
    continuation: EvidenceRef | None = None
    continuation_stamp: ContinuationStamp | None = None
    history_len: int = 0
    budget_reserved_usd: str = "0"
    usage_call_ids: tuple[str, ...] = ()
    attempts: int = 0                  # Session 1: prompt attempts (``run_prompt_id``)
    session_id: str = ""
    spec_json: str = ""                # the RunSpec as its own wire JSON
    checkpoint_ids: tuple[str, ...] = ()
    checkpoint_history_lens: tuple[int, ...] = ()
    background: bool = False           # Session 2: a background run stays in its Inbox flow
    lead_session: str = ""             # Session 3: the chat that delegated it (host-set)

    def __post_init__(self) -> None:
        _check_scope(self.scope)
        if self.step < 0 or self.last_event_seq < 0 or self.history_len < 0:
            raise ValueError("step, sequence and history length are >= 0")
        if len(self.checkpoint_ids) != len(self.checkpoint_history_lens):
            raise ValueError("every checkpoint id has a history length")


# ---------------------------------------------------------------------------
# L1: context manifest (spec §8)
# ---------------------------------------------------------------------------


class InclusionReason(StrEnum):
    MANDATORY_INSTRUCTION = "mandatory_instruction"
    ACTIVE_DEPENDENCY = "active_dependency"
    DIRECT_EVIDENCE = "direct_evidence"
    CONTINUATION = "continuation"
    OPTIONAL = "optional"


class ContextSection(StrEnum):
    A_POLICY = "A_policy"                # stable policy and tool definitions
    B_TASK = "B_task"                    # stable task context for this context generation
    C_CONTINUATION = "C_continuation"    # native conversation in required order
    D_EVIDENCE = "D_evidence"            # current evidence and new events
    E_REQUEST = "E_request"              # latest request or steering


@dataclass(frozen=True)
class ContextItem:
    item_id: str
    section: ContextSection
    reason: InclusionReason
    label: str                        # e.g. "recent_turn", "semantic_hit", "active_request"
    chars: int
    tokens_estimate: int
    verbatim: bool
    source_id: str = ""
    source_version: str = ""
    layer: str = "L1"


@dataclass(frozen=True)
class OmittedItem:
    item_id: str
    label: str
    why: str
    tokens_estimate: int = 0


@dataclass(frozen=True)
class ContextManifest:
    policy_version: str
    items: tuple[ContextItem, ...]
    omitted: tuple[OmittedItem, ...]
    mandatory_ids: tuple[str, ...]
    token_estimate: int
    token_uncertainty: int            # ± tokens
    cache_prefix_id: str              # digest of the stable A/B prefix
    coverage: str                     # "complete" | "partial"
    evidence_gaps: tuple[str, ...] = ()
    native_dependencies: tuple[str, ...] = ()
    created_ms: int = 0
    scope: str = GENERAL_SCOPE_WIRE


# ---------------------------------------------------------------------------
# Compaction (spec §10)
# ---------------------------------------------------------------------------


class CompactionOutcome(StrEnum):
    KEEP = "KEEP"
    COMPACTED = "COMPACTED"
    REHYDRATE = "REHYDRATE"
    DEFER = "DEFER"
    CANNOT_VALIDATE = "CANNOT_VALIDATE"


class CompactionTrigger(StrEnum):
    ECONOMIC = "economic"
    CAPACITY = "capacity"
    RECOVERY = "recovery"


@dataclass(frozen=True)
class ValidationCheck:
    name: str
    passed: bool
    detail: str = ""


@dataclass(frozen=True)
class CompactionDecision:
    outcome: CompactionOutcome
    reason: str
    trigger: CompactionTrigger | None
    cost_before_usd: str              # Decimal strings: estimated future context cost
    cost_after_usd: str
    assumptions: tuple[str, ...]
    uncertainty: str
    validation: tuple[ValidationCheck, ...] = ()
    committed: bool = False
    generation: int = 0
    archived: tuple[EvidenceRef, ...] = ()
    retained_native_parts: int = 0
    tokens_before: int = 0
    tokens_after: int = 0


# ---------------------------------------------------------------------------
# Semantic results and procedures (spec §14, §15)
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class SemanticResult:
    result_id: str
    operation: str                    # e.g. "classify_rows"
    operation_version: str
    model: ModelConfig
    input_hashes: tuple[str, ...]     # exact effective inputs, in order
    context_hash: str                 # taxonomy/definitions/instructions it depended on
    scope: str
    group_key: str                    # record / group / corpus scope of the result
    dependencies: DependencyManifest
    result_ref: str                   # encrypted payload id
    created_ms: int
    validation: ValidationStatus = ValidationStatus.UNVALIDATED
    evidence: tuple[str, ...] = ()
    freshness: FreshnessPolicy = field(default_factory=FreshnessPolicy)
    source_snapshot: tuple[SourceReference, ...] = ()
    cost_usd: str = "0"               # first-build cost, kept apart from refresh/repair
    task_family: str = ""

    def __post_init__(self) -> None:
        _check_id("result_id", self.result_id)
        _check_scope(self.scope)


class ProcedureState(StrEnum):
    CANDIDATE = "CANDIDATE"
    VALIDATING = "VALIDATING"
    ACTIVE = "ACTIVE"
    INVALIDATED = "INVALIDATED"
    REPAIRING = "REPAIRING"
    RETIRED = "RETIRED"


PROCEDURE_TRANSITIONS: Final[Mapping[ProcedureState, frozenset[ProcedureState]]] = {
    ProcedureState.CANDIDATE: frozenset({ProcedureState.VALIDATING, ProcedureState.RETIRED}),
    ProcedureState.VALIDATING: frozenset({ProcedureState.ACTIVE, ProcedureState.CANDIDATE,
                                          ProcedureState.RETIRED}),
    ProcedureState.ACTIVE: frozenset({ProcedureState.INVALIDATED, ProcedureState.RETIRED}),
    ProcedureState.INVALIDATED: frozenset({ProcedureState.REPAIRING, ProcedureState.RETIRED}),
    ProcedureState.REPAIRING: frozenset({ProcedureState.VALIDATING, ProcedureState.RETIRED}),
    ProcedureState.RETIRED: frozenset(),
}


@dataclass(frozen=True)
class Procedure:
    procedure_id: str
    version: int
    family: str                        # the bounded task family it serves
    title: str
    input_schema: str                  # canonical JSON Schema text
    output_schema: str
    graph_json: str                    # the plan (canonical JSON of the node list)
    scope: str
    state: ProcedureState
    created_ms: int
    preconditions: tuple[str, ...] = ()
    decision_points: tuple[str, ...] = ()   # node ids answered freshly by the model
    postconditions: tuple[str, ...] = ()
    effects: tuple[EffectClass, ...] = ()
    tool_versions: Mapping[str, str] = field(default_factory=dict)
    dependencies: DependencyManifest = field(default_factory=DependencyManifest)
    validated_runs: int = 0
    distinct_inputs: int = 0
    failed_runs: int = 0
    fallback_runs: int = 0
    compile_cost_usd: str = "0"
    repair_cost_usd: str = "0"
    useful_executions: int = 0
    fallback: str = "model"            # what happens when a precondition fails
    retired_reason: str = ""
    input_digests: tuple[str, ...] = ()   # distinct validated inputs (newest 50)

    def __post_init__(self) -> None:
        _check_id("procedure_id", self.procedure_id)
        _check_scope(self.scope)
        if self.version < 1:
            raise ValueError("version starts at 1")
