"""LangGraph per-request configurable dependencies.

Defines the ``AgentConfigurable`` TypedDict that carries ephemeral,
per-request injectable dependencies into graph nodes via
``config["configurable"]``.

These values are **never checkpointed** -- they are rebuilt fresh for
every invocation of the graph.  This is where service handles, tool
bindings, and timeout tuning live.

All fields use ``Any`` for service interfaces to avoid coupling the
graph definition to concrete implementations (the composition root
wires real instances at runtime).
"""

from __future__ import annotations

from typing import Any

from typing_extensions import TypedDict


class AgentConfigurable(TypedDict, total=False):
    """Per-request injectable dependencies for graph nodes.

    Passed via ``config={"configurable": AgentConfigurable(...)}`` when
    invoking the graph.  Every field is optional (``total=False``) because
    the caller assembles only what the current request needs.
    """

    # ------------------------------------------------------------------
    # Checkpointing / threading
    # ------------------------------------------------------------------
    thread_id: str  # Maps to session_id for LangGraph checkpoint partitioning

    # ------------------------------------------------------------------
    # Core service handles (rebuilt or fetched per-request)
    # ------------------------------------------------------------------
    ipc_bridge: Any  # IPCBridge instance for sending messages to the frontend
    memory_manager: Any  # MemoryManager instance for session/note/memory operations
    audit_logger: Any  # AuditLogger instance for structured audit trail
    event_bus: Any  # EventBus instance for decoupled event dispatch
    runtime_services: Any  # RuntimeServices instance (timeout helpers, note resolution, etc.)
    gemini_client: Any  # GeminiClient -- used for embeddings and image generation ONLY

    # ------------------------------------------------------------------
    # Client connection
    # ------------------------------------------------------------------
    client: Any  # ClientConnection handle for IPC message delivery
    request_id: str  # Current request identifier (duplicated here for convenience)

    # ------------------------------------------------------------------
    # Model and tool bindings (constructed per-request by the composition root)
    # ------------------------------------------------------------------
    model_with_tools: Any  # ChatGoogleGenerativeAI.bind_tools() result -- the callable model
    tools_by_name: dict  # Mapping of tool name (str) -> LangChain BaseTool instance
    base_system_instruction: str  # Base system prompt before mode/identity injection

    # ------------------------------------------------------------------
    # Mode handling
    # ------------------------------------------------------------------
    mode_handler: Any  # Constructed ModeHandler instance (DirectModeHandler / PlanModeHandler / TeacherModeHandler)

    # ------------------------------------------------------------------
    # Per-request tool contexts (built fresh each invocation)
    # ------------------------------------------------------------------
    note_tool_ctx: Any  # NoteToolContext -- wired with session, memory_manager, closures
    image_tool_ctx: Any  # ImageToolContext -- extends NoteToolContext with Gemini image config
    screen_tool_ctx: Any  # ScreenToolContext -- IPC-delegated screen capture wiring

    # ------------------------------------------------------------------
    # Streaming
    # ------------------------------------------------------------------
    streaming_handler_factory: Any  # Callable that produces a StreamingHandler for the current client/request

    # ------------------------------------------------------------------
    # Tool policy
    # ------------------------------------------------------------------
    destructive_tool_names: frozenset  # Tool names requiring user confirmation before execution
    plan_mode_allowed_tools: frozenset  # Tool names permitted in plan-mode (discovery + planning subset)

    # ------------------------------------------------------------------
    # Timeout configuration (seconds)
    #
    # Mirrors the timeout config values from PromptOrchestrator.__init__
    # so that graph nodes can enforce per-phase time budgets without
    # reaching back into the composition root.
    # ------------------------------------------------------------------
    model_timeout_seconds: float  # Base timeout for model.generate_content
    tool_timeout_seconds: float  # Timeout for synchronous tool execution
    confirmation_timeout_seconds: float  # Timeout for destructive-tool user confirmation
    image_timeout_seconds: float  # Timeout for image generation operations
    db_timeout_seconds: float  # Timeout for database / memory-manager operations
    prompt_timeout_seconds: float  # Overall prompt-level timeout budget

    # ------------------------------------------------------------------
    # Timeout multipliers (applied by nodes based on mode / deep_think)
    # ------------------------------------------------------------------
    deep_think_model_timeout_multiplier: float
    teacher_model_timeout_multiplier: float
    continuation_model_timeout_multiplier: float
    model_timeout_max_seconds: float
