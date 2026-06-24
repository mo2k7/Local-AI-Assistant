"""LangGraph agent state definition.

Defines the ``AgentState`` TypedDict that flows through every node in the
LangGraph StateGraph.  Each field group maps directly to mutable state
tracked by the legacy ``PromptOrchestrator.process_prompt()`` method.

Design rules:
  - All fields use concrete base types (str, int, bool, dict, list, bytes).
    No ``Optional``, no ``Union``, no ``| None`` -- LangGraph TypedDicts
    must be flat and JSON-checkpoint-friendly (except ``bytes`` which is
    explicitly ephemeral).
  - The graph's entry node is responsible for populating sensible defaults
    for every field not supplied by the caller.
  - ``messages`` uses the LangGraph built-in ``add_messages`` reducer so
    the framework handles append/dedup semantics automatically.
"""

from __future__ import annotations

from typing import Annotated, Any

from langchain_core.messages import BaseMessage
from langgraph.graph import add_messages
from typing_extensions import TypedDict

from agent_host.contracts.types.domain import ExecutionMode, MemoryMode


class AgentState(TypedDict):
    """Complete mutable state flowing through the LangGraph StateGraph.

    Every piece of mutable data that ``PromptOrchestrator.process_prompt()``
    tracks -- whether as a local variable, a constructor-injected dict, or
    a closure capture -- has a corresponding field here.
    """

    # ------------------------------------------------------------------
    # Message history (LangGraph-managed)
    #
    # Uses the built-in ``add_messages`` reducer so new messages are
    # appended (with deduplication by ID) rather than overwritten.
    # ------------------------------------------------------------------
    messages: Annotated[list[BaseMessage], add_messages]

    # ------------------------------------------------------------------
    # Request context (set once at graph entry, read-only thereafter)
    #
    # Mirrors the parameters of ``process_prompt()`` and the fields
    # extracted from the incoming ``IncomingRequest``.
    # ------------------------------------------------------------------
    request_id: str
    session_id: str
    correlation_id: str
    client_address: str
    user_prompt: str
    model_name: str
    execution_mode: ExecutionMode
    memory_mode: MemoryMode
    verbosity_level: int
    presentation_style: str
    stream_animation_style: str
    browse_profile: str
    deep_think: bool
    input_paths: list[str]

    # ------------------------------------------------------------------
    # Dynamic state (updated by nodes throughout the graph)
    #
    # Tracks the system instruction, augmented prompt, memory context
    # bundle, chain depth counter, and final response accumulator.
    # ------------------------------------------------------------------
    system_instruction: str
    augmented_prompt: str
    context_bundle: dict  # Serialized MemoryContextBundle -- must be JSON-safe for checkpointing
    resolved_user_prompt: str  # The effective root prompt (may differ from user_prompt after clarification)
    chain_depth: int
    max_chain_depth: int
    final_response: str
    should_continue: bool

    # ------------------------------------------------------------------
    # Plan mode state
    #
    # Captures the full lifecycle of plan-mode processing: clarification
    # rounds, discovery budget tracking, plan approval, alignment scoring,
    # option learning, and retry flags.  Mirrors the local variables in
    # the plan-mode branches of ``process_prompt()``.
    # ------------------------------------------------------------------
    plan_id: str
    plan_approved: bool
    plan_mode_auto_execute: bool  # True when user approved execution and mode switched to DIRECT
    plan_mode_is_followup: bool  # True when this prompt is a follow-up to an existing plan
    plan_mode_requires_unified_planning: bool  # True when the prompt has actionable file-op intent
    clarification_state: dict  # Serialized PlanClarificationState -- must be JSON-safe
    clarification_round: int
    clarification_context_block: str  # Pre-built context block from resolved clarification answers
    plan_mode_clarification_resolved_this_turn: bool
    plan_mode_clarification_required: bool
    discovery_budget: int
    discovery_calls_made: int
    plan_created_at: float  # Timestamp for TTL-based expiry (orchestrator uses 600s)
    plan_mode_planner_used: bool  # Whether planner/plan_ops has been called (includes bootstrap)
    plan_mode_plan_produced: bool  # Whether a plan has actually been produced (excludes bootstrap analyze)
    plan_mode_alignment_retry_used: bool  # One-shot flag: alignment repair continuation attempted
    plan_mode_post_clarification_retry_used: bool  # One-shot flag: post-clarification retry attempted
    plan_mode_nudge_used: bool  # One-shot flag: planner nudge continuation attempted
    unified_planning_context_block: str  # Bootstrap planner context injected into prompt
    session_learning_for_ranking: dict  # Per-session option learning scores {dimension: {option: weight}}
    global_learning_for_ranking: dict  # Global option learning scores {dimension: {option: weight}}

    # ------------------------------------------------------------------
    # Tool execution state
    #
    # Tracks the currently executing tool, its arguments, result, and
    # whether a destructive-tool confirmation is pending.  Also carries
    # the ephemeral screen capture bytes from ``read_screen``.
    # ------------------------------------------------------------------
    current_tool_name: str
    current_tool_args: dict
    tool_result: str
    pending_confirmation: bool
    screen_capture_bytes: bytes  # Ephemeral -- NOT JSON-checkpoint-safe; OK because it's transient

    # ------------------------------------------------------------------
    # Browse / web audit state
    #
    # Tracks whether ``browse_web`` was called this turn and whether the
    # live-web-audit self-check continuation has been used.
    # ------------------------------------------------------------------
    browse_web_called_this_turn: bool
    live_web_audit_used: bool

    # ------------------------------------------------------------------
    # Teacher mode state
    #
    # Tracks automatic note capture and which completion tools have fired
    # during this turn (so the post-generation hook knows whether to
    # auto-capture a study note).
    # ------------------------------------------------------------------
    teacher_note_captured: bool
    teacher_completion_tools_used: list[str]

    # ------------------------------------------------------------------
    # Conversation chain bookkeeping
    #
    # ``last_non_terminal_result`` stores the most recent tool execution
    # output + card payload so it can be surfaced if the chain hits the
    # depth limit without a final model answer.
    # ------------------------------------------------------------------
    last_non_terminal_result_text: str  # Tool output text from the most recent non-terminal tool call
    last_non_terminal_result_payload: dict  # Tool card payload dict from the most recent non-terminal call

    # ------------------------------------------------------------------
    # Error state
    #
    # Set by any node that encounters a terminal error.  The graph's
    # error-handling edge inspects these to route to the error response
    # node.
    # ------------------------------------------------------------------
    error: str
    error_code: int
