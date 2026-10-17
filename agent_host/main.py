#!/usr/bin/env python3
"""CLI entrypoint for the Personal macOS AI Agent.

This module provides the command-line interface for interacting with
the AI agent. It integrates all core modules to process natural language
prompts and determine appropriate tool calls.

It also provides IPC server mode for communication with the SwiftUI frontend.
"""

import argparse
import asyncio
import hashlib
import json
import logging
import os
import signal
import time
import sys
from pathlib import Path
from typing import Any, NoReturn

from dotenv import load_dotenv

from agent_host.audit_logger import AuditLogger, AuditLogError, EventType
from agent_host.config import Config, ConfigurationError
from agent_host.gemini_client import (
    GeminiClient,
    GeminiAPIError,
    GeminiClientError,
    GeminiRateLimitError,
    GeminiServerError,
)
from agent_host.schema_validator import (
    SchemaValidator,
    SchemaLoadError,
    SchemaNotFoundError,
    ValidationFailedError,
)
from agent_host.tool_parser import ToolCallParser, MalformedResponseError
from agent_host.system_prompt import build_system_prompt, inject_model_identity
from agent_host.system_prompt import SystemPromptLoadError
from agent_host.memory.embeddings import EmbeddingService
from agent_host.memory.manager import MemoryManager
from agent_host.memory.migration import MemoryMigrationError, run_preflight_migration
from agent_host.memory.store import get_db_metrics_snapshot
from agent_host.observability import configure_logging
from agent_host.observability import (
    reset_request_context,
    set_request_context,
)
from agent_host.response_sanitizer import (
    looks_like_json_payload,
    sanitize_user_visible_response,
)
from agent_host.tools.executor import ToolExecutionError, ToolExecutor

logger = logging.getLogger(__name__)

# Exit codes
EXIT_SUCCESS = 0
EXIT_CONFIG_ERROR = 1
EXIT_API_ERROR = 2
EXIT_VALIDATION_ERROR = 3


from agent_host.core.services.prompt_service import (  # noqa: E402
    _VERBOSITY_LEVEL_BY_NAME,
    _format_exception_message,
    _format_tool_execution_output,
    _model_supports_native_deep_think,
    _normalize_session_id,
    _parse_browse_profile_strict,
    _parse_deep_think_flag_strict,
    _parse_execution_mode_strict,
    _parse_memory_mode,
    _parse_memory_mode_strict,
    _parse_presentation_style_strict,
    _parse_stream_animation_style_strict,
    _parse_verbosity_level_strict,
    _resolve_model_timeout_seconds,
    _resolve_prompt_timeout_seconds,
    _safe_env_float,
    _safe_env_int,
)

# ---------------------------------------------------------------------------
# Plan-mode logic (co-located in adapters/modes/plan/state_machine.py)
# ---------------------------------------------------------------------------
from agent_host.adapters.modes.plan.state_machine import (  # noqa: E402
    PlanClarificationState,
    _preload_plan_mode_nlp_classifier,
)

# Canonical definition lives in contracts.types.domain; re-exported here
# for backward compatibility with all existing references.
from agent_host.contracts.types.domain import ExecutionMode  # noqa: E402,F811


def setup_logging(verbose: bool) -> None:
    """Configure logging based on verbosity setting.
    
    Args:
        verbose: If True, enable DEBUG level logging. Otherwise INFO.
    """
    configure_logging(verbose=verbose)


def create_argument_parser() -> argparse.ArgumentParser:
    """Create and configure the argument parser.
    
    Returns:
        Configured ArgumentParser instance.
    """
    parser = argparse.ArgumentParser(
        prog="ai-agent",
        description="Personal macOS AI Agent - Process natural language prompts to determine tool calls",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  ai-agent "Find all Python files in my Documents folder"
  ai-agent --verbose "Get metadata for ~/Desktop/report.pdf"
  ai-agent --dry-run "Open the Notes app"
  ai-agent --server  # Run IPC server for SwiftUI frontend

Exit Codes:
  0 - Success
  1 - Configuration error (missing API key, invalid config)
  2 - API error (rate limit, network issues)
  3 - Validation error (invalid tool call arguments)
        """,
    )
    
    parser.add_argument(
        "prompt",
        type=str,
        nargs="?",
        default=None,
        help="Natural language prompt describing the desired action",
    )
    
    parser.add_argument(
        "-v", "--verbose",
        action="store_true",
        help="Enable verbose output with debug logging",
    )
    
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Don't call API, just show configuration",
    )
    
    parser.add_argument(
        "--no-color",
        action="store_true",
        help="Disable colored output",
    )
    
    parser.add_argument(
        "--server",
        action="store_true",
        help="Run IPC server for SwiftUI frontend communication",
    )
    
    parser.add_argument(
        "--host",
        type=str,
        default="127.0.0.1",
        help="WebSocket host/interface for IPC server",
    )

    parser.add_argument(
        "--port",
        type=int,
        default=8765,
        help="WebSocket TCP port for IPC server",
    )
    
    return parser


def print_error(message: str, no_color: bool = False) -> None:
    """Print an error message to stderr.
    
    Args:
        message: Error message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Error: {message}", file=sys.stderr)
    else:
        print(f"\033[91mError:\033[0m {message}", file=sys.stderr)


def print_success(message: str, no_color: bool = False) -> None:
    """Print a success message to stdout.
    
    Args:
        message: Success message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Success: {message}")
    else:
        print(f"\033[92mSuccess:\033[0m {message}")


def print_info(message: str, no_color: bool = False) -> None:
    """Print an info message to stdout.
    
    Args:
        message: Info message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Info: {message}")
    else:
        print(f"\033[94mInfo:\033[0m {message}")


def run_dry_run(config: Config, no_color: bool = False) -> None:
    """Execute a dry run showing configuration without calling API.
    
    Args:
        config: Configuration instance.
        no_color: If True, don't use ANSI colors.
    """
    print_info("Dry run mode - showing configuration:", no_color)
    print()
    print(f"Model: {config.model_name or '<auto-resolve from live catalog>'}")
    print(f"Require No-Training: {config.require_no_training}")
    print(f"Use Vertex AI: {config.use_vertexai}")
    if config.use_vertexai:
        print(f"Vertex Project: {config.vertex_project}")
        print(f"Vertex Location: {config.vertex_location}")
    print(f"Schemas Directory: {config.schemas_dir}")
    print(f"Audit Log Path: {config.audit_log_path}")
    print(f"Audit Include Prompt: {bool(getattr(config, 'audit_include_prompt', False))}")
    print(f"Memory Root: {config.memory_root}")
    print(f"Max Retries: {config.max_retries}")
    print(f"Retry Delay: {config.retry_delay}s")
    
    # Check schemas directory
    if config.validate_schemas_dir():
        schema_files = list(config.schemas_dir.glob("*.json"))
        print(f"Schemas Found: {len(schema_files)}")
        for schema_file in schema_files:
            print(f"  - {schema_file.name}")
    else:
        print("Schemas Status: NOT FOUND or empty")


def _build_strict_tool_executor(
    config: Config,
    event_bus: Any,
    *,
    circuit_breaker: Any | None = None,
    idempotency_store: Any | None = None,
    operation_journal: Any | None = None,
) -> tuple[ToolExecutor, list[Path]]:
    """Build the required sync tool plugins and fail closed on any startup issue."""
    from agent_host.adapters.tools.create_directory import CreateDirectoryPlugin
    from agent_host.adapters.tools.open_item import OpenItemPlugin
    from agent_host.adapters.tools.read_document import ReadDocumentPlugin
    from agent_host.adapters.tools.planner import PlannerPlugin
    from agent_host.adapters.tools.plan_ops import PlanOpsPlugin
    from agent_host.adapters.tools.apply_ops import ApplyOpsPlugin
    from agent_host.adapters.tools.browse_web import BrowseWebPlugin
    from agent_host.adapters.tools.search_files import SearchFilesPlugin
    from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.planning import (
        UnifiedPlanningEngine,
        UnifiedPlanningSecurityError,
        UnifiedPlanningUnavailableError,
    )

    try:
        planner_engine = UnifiedPlanningEngine()
    except (UnifiedPlanningUnavailableError, UnifiedPlanningSecurityError) as exc:
        raise RuntimeError(
            f"Secure unified-planning engine initialization failed: {exc}"
        ) from exc

    plan_store = InMemoryPlanStore()
    roots_list = [
        root.expanduser().resolve(strict=False) for root in config.allowed_roots
    ]
    roots_list = list(dict.fromkeys(roots_list))

    plugin_specs: list[tuple[str, Any, dict[str, Any]]] = [
        ("create_directory", CreateDirectoryPlugin, {"allowed_roots": roots_list}),
        (
            "open_item",
            OpenItemPlugin,
            {"allowed_roots": roots_list, "enable": config.enable_open_item},
        ),
        ("read_document", ReadDocumentPlugin, {"allowed_roots": roots_list}),
        (
            "planner",
            PlannerPlugin,
            {
                "planner_engine": planner_engine,
                "plan_store": plan_store,
                "allowed_roots": roots_list,
            },
        ),
        (
            "plan_ops",
            PlanOpsPlugin,
            {
                "planner_engine": planner_engine,
                "plan_store": plan_store,
                "allowed_roots": roots_list,
            },
        ),
        (
            "apply_ops",
            ApplyOpsPlugin,
            {
                "plan_store": plan_store,
                "allowed_roots": roots_list,
                "enable_open_item": config.enable_open_item,
                "operation_journal": operation_journal,
            },
        ),
        ("browse_web", BrowseWebPlugin, {}),
        (
            "search_files",
            SearchFilesPlugin,
            {
                "allowed_roots": roots_list,
                "search_scan_limit": max(200, int(config.search_scan_limit)),
            },
        ),
        ("computer_use", ComputerUsePlugin, {}),
    ]

    plugins: list[Any] = []
    expected_plugin_names: list[str] = []
    for plugin_name, plugin_cls, kwargs in plugin_specs:
        try:
            plugin = plugin_cls(**kwargs)
        except Exception as exc:
            raise RuntimeError(
                f"Required plugin '{plugin_name}' failed to initialize: {exc}"
            ) from exc
        plugins.append(plugin)
        expected_plugin_names.append(plugin_name)

    tool_executor = ToolExecutor(
        plugins=plugins,
        event_bus=event_bus,
        circuit_breaker=circuit_breaker,
        idempotency_store=idempotency_store,
    )
    registered_plugin_names = set(tool_executor.list_plugins())
    missing_plugins = [
        plugin_name
        for plugin_name in expected_plugin_names
        if plugin_name not in registered_plugin_names
    ]
    if missing_plugins:
        raise RuntimeError(
            "Required plugins were not registered: " + ", ".join(sorted(missing_plugins))
        )

    health_status = tool_executor.get_health_status()
    unhealthy_plugins = {
        plugin_name: health_status.get(plugin_name, {}).get("error") or "health check failed"
        for plugin_name in expected_plugin_names
        if not health_status.get(plugin_name, {}).get("ok")
    }
    if unhealthy_plugins:
        details = ", ".join(
            f"{name}: {reason}" for name, reason in sorted(unhealthy_plugins.items())
        )
        raise RuntimeError(f"Required plugin health checks failed: {details}")

    return tool_executor, roots_list


def _build_async_plugins() -> dict[str, Any]:
    """Build async tool plugins and fail closed on duplicate or broken plugins."""
    from agent_host.adapters.tools.manage_notes import ManageNotesPlugin
    from agent_host.adapters.tools.generate_image import GenerateImagePlugin
    from agent_host.adapters.tools.read_screen import ReadScreenPlugin

    async_plugins: dict[str, Any] = {}
    for plugin_cls in (ManageNotesPlugin, GenerateImagePlugin, ReadScreenPlugin):
        try:
            plugin = plugin_cls()
        except Exception as exc:
            raise RuntimeError(
                f"Required async plugin '{plugin_cls.__name__}' failed to initialize: {exc}"
            ) from exc
        if plugin.name in async_plugins:
            raise RuntimeError(f"Duplicate async plugin registration: {plugin.name}")
        async_plugins[plugin.name] = plugin

    return async_plugins


async def run_server(
    config: Config,
    host: str = "127.0.0.1",
    port: int = 8765,
    verbose: bool = False,
) -> int:
    """Run the IPC server for SwiftUI frontend communication.
    
    Args:
        config: Configuration instance.
        host: WebSocket host/interface to bind.
        port: WebSocket TCP port to bind.
        verbose: Whether verbose mode is enabled.
    Returns:
        Exit code (0 for success, non-zero for errors).
    """
    from agent_host.ipc.server import IPCServer, ClientConnection
    from agent_host.ipc.protocol import (
        PROTOCOL_VERSION,
        IncomingRequest,
        ErrorMessage,
        ResultMessage,
        SystemMessage,
    )
    from agent_host.ipc.hot_reload import init_reload_manager, is_hot_reload_enabled, ReloadEvent
    
    logger = logging.getLogger(__name__)
    if verbose:
        logger.info("IPC server running with verbose mode enabled")
    try:
        audit_logger = AuditLogger(config.audit_log_path)
        audit_logger.log_event(
            EventType.STARTUP,
            {
                "mode": "ipc_server",
                "model": config.model_name or "<auto-resolve-from-live-catalog>",
                "endpoint": f"ws://{host}:{port}",
            },
        )
    except AuditLogError as e:
        logger.error("Audit logging initialization failed: %s", e)
        return EXIT_CONFIG_ERROR
    
    # Initialize components
    try:
        validator = SchemaValidator(config.schemas_dir)
        tools = validator.get_all_tools_for_gemini()
        logger.info(f"Loaded {len(tools)} tool schemas")
    except SchemaLoadError as e:
        logger.error(f"Schema loading error: {e}")
        return EXIT_CONFIG_ERROR
    
    if not tools:
        logger.error("No tool schemas found in schemas directory")
        return EXIT_CONFIG_ERROR

    try:
        migration_result = run_preflight_migration(config.memory_root)
        if migration_result.already_migrated:
            logger.info(
                "Memory preflight migration already completed (marker=%s)",
                migration_result.marker_path,
            )
        else:
            logger.info(
                "Memory preflight migration completed (upgraded_hmac_rows=%s removed_ghost_sessions=%s backup=%s marker=%s)",
                migration_result.upgraded_hmac_rows,
                migration_result.removed_ghost_sessions,
                migration_result.backup_path,
                migration_result.marker_path,
            )
    except MemoryMigrationError as exc:
        logger.error("Strict memory migration failed: %s", exc)
        return EXIT_CONFIG_ERROR

    # Initialize secure session memory manager
    try:
        memory_manager = MemoryManager(config.memory_root)
        logger.info("Memory manager initialized at %s", config.memory_root)
    except Exception as e:
        logger.error("Failed to initialize memory manager: %s", e)
        return EXIT_CONFIG_ERROR

    # ------------------------------------------------------------------
    # Event bus (optional, decoupled pub/sub for audit & cross-cutting)
    # ------------------------------------------------------------------
    from agent_host.adapters.event_bus import InMemoryEventBus
    event_bus = InMemoryEventBus()

    from agent_host.core.reliability import (
        ActiveRequestStore,
        OperationJournal,
        OutboundMessageQueue,
        RequestLifecycleTracker,
        RuntimeSelfCheck,
        ToolCircuitBreaker,
        ToolIdempotencyStore,
    )

    reliability_root = config.memory_root / "reliability"
    active_request_store = ActiveRequestStore(reliability_root / "active_requests.json")
    request_lifecycle = RequestLifecycleTracker(active_request_store)
    outbound_queue = OutboundMessageQueue(reliability_root / "ipc_outbox.jsonl")
    tool_circuit_breaker = ToolCircuitBreaker()
    tool_idempotency_store = ToolIdempotencyStore()
    operation_journal = OperationJournal(reliability_root / "operation_journal.jsonl")
    runtime_self_check = RuntimeSelfCheck(
        lifecycle=request_lifecycle,
        outbox=outbound_queue,
        active_store=active_request_store,
        circuit_breaker=tool_circuit_breaker,
    )

    # Build tool plugins strictly (composition root).
    try:
        tool_executor, roots_list = _build_strict_tool_executor(
            config,
            event_bus,
            circuit_breaker=tool_circuit_breaker,
            idempotency_store=tool_idempotency_store,
            operation_journal=operation_journal,
        )
        logger.info(
            "Tool executor initialized (roots=%s, plugins=%s)",
            [str(root) for root in roots_list],
            tool_executor.list_plugins(),
        )
    except Exception as e:
        logger.error("Failed to initialize tool executor: %s", e)
        return EXIT_CONFIG_ERROR

    # Async tool plugins (note/image/screen — dispatched per-request with context).
    try:
        _async_plugins = _build_async_plugins()
    except Exception as e:
        logger.error("Failed to initialize async tool plugins: %s", e)
        return EXIT_CONFIG_ERROR

    # Initialize Gemini client
    try:
        gemini_client = GeminiClient(
            api_key=config.gemini_api_key,
            model_name=config.model_name,
            max_retries=config.max_retries,
            retry_delay=config.retry_delay,
            require_no_training=config.require_no_training,
            use_vertexai=config.use_vertexai,
            vertex_project=config.vertex_project,
            vertex_location=config.vertex_location,
        )
        config.model_name = gemini_client.resolve_text_model(config.model_name or None)
        logger.info("Gemini client initialized")
    except Exception as e:
        logger.error(f"Failed to initialize Gemini client: {e}")
        return EXIT_CONFIG_ERROR

    # Wire semantic embedding service (uses Gemini text-embedding-004)
    try:
        embedding_client = getattr(gemini_client, "_client", gemini_client)
        embedding_service = EmbeddingService(embedding_client)
        memory_manager.set_embedding_service(embedding_service)
        logger.info("Semantic embedding service initialized")
    except Exception as e:
        logger.error("Embedding service initialization failed: %s", e)
        return EXIT_CONFIG_ERROR

    ipc_auth_token = os.environ.get("AI_AGENT_IPC_AUTH_TOKEN", "").strip()
    if not ipc_auth_token:
        if os.environ.get("PYTEST_CURRENT_TEST"):
            ipc_auth_token = "test-ipc-auth-token"
            logger.warning(
                "AI_AGENT_IPC_AUTH_TOKEN missing under pytest; using deterministic test token."
            )
        else:
            logger.error(
                "Missing required AI_AGENT_IPC_AUTH_TOKEN. Refusing to start unauthenticated IPC server."
            )
            return EXIT_CONFIG_ERROR

    # Create IPC server
    server_max_clients = max(1, _safe_env_int("AI_AGENT_IPC_MAX_CLIENTS", 128))
    server = IPCServer(
        host=host,
        port=port,
        max_clients=server_max_clients,
        require_auth=True,
        auth_token=ipc_auth_token,
        required_protocol_version=PROTOCOL_VERSION,
    )
    
    # Build base system prompt once at startup (cached for all requests).
    # Model identity is injected per-request via inject_model_identity().
    try:
        base_system_instruction = build_system_prompt(tools)
        logger.info(
            "Base system prompt loaded (%s chars, %s tools injected)",
            len(base_system_instruction),
            len(tools),
        )
    except SystemPromptLoadError as e:
        logger.error("System prompt load error: %s", e)
        return EXIT_CONFIG_ERROR

    # Track active prompt tasks for cancellation and lifecycle management
    active_prompt_tasks: dict[str, asyncio.Task[None]] = {}
    cancelled_prompt_requests: set[str] = set()

    from agent_host.core.services.ipc_bridge import IPCBridge
    ipc_bridge = IPCBridge(
        server=server,
        active_tasks=active_prompt_tasks,
        cancelled_requests=cancelled_prompt_requests,
        outbox=outbound_queue,
        lifecycle=request_lifecycle,
    )

    client_prompt_index: dict[str, set[str]] = {}
    device_registry: dict[str, dict[str, Any]] = {}
    pending_tool_confirmations: dict[str, tuple[str, asyncio.Future[bool]]] = {}
    pending_screen_captures: dict[str, tuple[str, asyncio.Future[dict | None]]] = {}
    pending_tool_proxies: dict[str, tuple[str, asyncio.Future[dict[str, Any]]]] = {}
    plan_mode_clarification_states: dict[str, PlanClarificationState] = {}
    plan_mode_sessions_with_plan: dict[str, float] = {}  # session_id → timestamp
    # Runtime-only planner preference learning. Not persisted to memory DB.
    plan_mode_option_learning_by_session: dict[str, dict[str, dict[str, float]]] = {}
    plan_mode_option_learning_global: dict[str, dict[str, float]] = {}
    destructive_tool_names = {"apply_ops"}
    plan_mode_allowed_tools = {
        "planner",
        "plan_ops",
        "search_files",
        "read_document",
        "read_screen",
        "manage_notes",
        "generate_image",
        "browse_web",
    }
    confirmation_timeout_seconds = 60.0
    db_timeout_seconds = _safe_env_float("AI_AGENT_DB_TIMEOUT_SECONDS", 20.0)
    model_timeout_seconds = _safe_env_float("AI_AGENT_MODEL_TIMEOUT_SECONDS", 180.0)
    image_timeout_seconds = max(
        1.0,
        _safe_env_float("AI_AGENT_IMAGE_TIMEOUT_SECONDS", config.image_timeout_seconds),
    )
    image_output_root = config.image_output_root.expanduser().resolve(strict=False)
    image_model_override = config.image_model_override
    deep_think_model_timeout_multiplier = _safe_env_float(
        "AI_AGENT_DEEP_THINK_MODEL_TIMEOUT_MULTIPLIER",
        1.25,
    )
    teacher_model_timeout_multiplier = _safe_env_float(
        "AI_AGENT_TEACHER_MODEL_TIMEOUT_MULTIPLIER",
        1.10,
    )
    continuation_model_timeout_multiplier = _safe_env_float(
        "AI_AGENT_CONTINUATION_MODEL_TIMEOUT_MULTIPLIER",
        1.15,
    )
    model_timeout_max_seconds = _safe_env_float("AI_AGENT_MODEL_TIMEOUT_MAX_SECONDS", 300.0)
    tool_timeout_seconds = _safe_env_float("AI_AGENT_TOOL_TIMEOUT_SECONDS", 120.0)
    prompt_timeout_seconds = _safe_env_float("AI_AGENT_PROMPT_TIMEOUT_SECONDS", 300.0)
    prompt_timeout_max_seconds = _safe_env_float("AI_AGENT_PROMPT_TIMEOUT_MAX_SECONDS", 900.0)
    max_tool_chain_depth = _safe_env_int("AI_AGENT_MAX_TOOL_CHAIN_DEPTH", 100)
    read_screen_ocr_max_chars = max(800, _safe_env_int("AI_AGENT_READ_SCREEN_OCR_MAX_CHARS", 12000))
    read_screen_ocr_max_lines = max(20, _safe_env_int("AI_AGENT_READ_SCREEN_OCR_MAX_LINES", 220))
    db_metrics_interval_seconds = _safe_env_float(
        "AI_AGENT_DEBUG_DB_METRICS_INTERVAL_SECONDS", 15.0
    )
    db_metrics_enabled = os.environ.get("AI_AGENT_DEBUG_DB_METRICS", "0").strip() == "1"
    db_metrics_task: asyncio.Task[None] | None = None
    self_check_task: asyncio.Task[None] | None = None
    plan_mode_nlp_preload_task: asyncio.Task[None] | None = None

    # ------------------------------------------------------------------
    # Runtime services (shared utilities for handlers and orchestrator)
    # ------------------------------------------------------------------
    from agent_host.core.services.runtime_services import RuntimeServices

    runtime = RuntimeServices(
        ipc_bridge=ipc_bridge,
        memory_manager=memory_manager,
        db_timeout_seconds=db_timeout_seconds,
        active_prompt_tasks=active_prompt_tasks,
        cancelled_prompt_requests=cancelled_prompt_requests,
        client_prompt_index=client_prompt_index,
        device_registry=device_registry,
        pending_tool_confirmations=pending_tool_confirmations,
        pending_screen_captures=pending_screen_captures,
        lifecycle=request_lifecycle,
    )

    # ------------------------------------------------------------------
    # Mode handler factory + plan mode module injection (F2: DI)
    # ------------------------------------------------------------------
    from agent_host.adapters.modes.direct import DirectModeHandler
    from agent_host.adapters.modes.plan import PlanModeHandler
    from agent_host.adapters.modes.teacher import TeacherModeHandler
    from agent_host.adapters.modes.plan import state_machine as plan_mode_ops  # noqa: E501
    from agent_host.adapters.modes.plan import prompts as plan_mode_prompts
    from agent_host.adapters.modes.teacher.config import TEACHER_NOTE_COMPLETION_TOOLS

    def _create_mode_handler(execution_mode: ExecutionMode, context: dict) -> Any:
        if execution_mode == ExecutionMode.PLAN:
            return PlanModeHandler(**{
                k: v for k, v in context.items()
                if k in ("is_followup", "requires_unified_planning", "discovery_budget", "allowed_tools")
            })
        elif execution_mode == ExecutionMode.TEACHER:
            return TeacherModeHandler(**{
                k: v for k, v in context.items()
                if k in ("memory_manager", "send_status", "session_id")
            })
        else:
            return DirectModeHandler()

    # ------------------------------------------------------------------
    # Prompt orchestrator
    # ------------------------------------------------------------------
    from agent_host.core.orchestrator import PromptOrchestrator

    orchestrator = PromptOrchestrator(
        gemini_client=gemini_client,
        memory_manager=memory_manager,
        tool_executor=tool_executor,
        ipc_bridge=ipc_bridge,
        audit_logger=audit_logger,
        server=server,
        validator=validator,
        config=config,
        mode_handler_factory=_create_mode_handler,
        plan_mode_ops=plan_mode_ops,
        plan_mode_prompts=plan_mode_prompts,
        teacher_completion_tools=TEACHER_NOTE_COMPLETION_TOOLS,
        tools=tools,
        base_system_instruction=base_system_instruction,
        async_plugins=_async_plugins,
        plan_mode_clarification_states=plan_mode_clarification_states,
        plan_mode_sessions_with_plan=plan_mode_sessions_with_plan,
        plan_mode_option_learning_by_session=plan_mode_option_learning_by_session,
        plan_mode_option_learning_global=plan_mode_option_learning_global,
        pending_tool_confirmations=pending_tool_confirmations,
        pending_screen_captures=pending_screen_captures,
        pending_tool_proxies=pending_tool_proxies,
        active_prompt_tasks=active_prompt_tasks,
        cancelled_prompt_requests=cancelled_prompt_requests,
        client_prompt_index=client_prompt_index,
        device_registry=device_registry,
        confirmation_timeout_seconds=confirmation_timeout_seconds,
        db_timeout_seconds=db_timeout_seconds,
        model_timeout_seconds=model_timeout_seconds,
        image_timeout_seconds=image_timeout_seconds,
        image_output_root=image_output_root,
        image_model_override=image_model_override,
        deep_think_model_timeout_multiplier=deep_think_model_timeout_multiplier,
        teacher_model_timeout_multiplier=teacher_model_timeout_multiplier,
        continuation_model_timeout_multiplier=continuation_model_timeout_multiplier,
        model_timeout_max_seconds=model_timeout_max_seconds,
        tool_timeout_seconds=tool_timeout_seconds,
        prompt_timeout_seconds=prompt_timeout_seconds,
        prompt_timeout_max_seconds=prompt_timeout_max_seconds,
        max_tool_chain_depth=max_tool_chain_depth,
        read_screen_ocr_max_chars=read_screen_ocr_max_chars,
        read_screen_ocr_max_lines=read_screen_ocr_max_lines,
        destructive_tool_names=destructive_tool_names,
        plan_mode_allowed_tools=plan_mode_allowed_tools,
        run_blocking_with_timeout=runtime.run_blocking_with_timeout,
        client_capabilities_for=runtime.client_capabilities_for,
        broadcast_session_refresh=runtime.broadcast_session_refresh,
        resolve_note_id=runtime.resolve_note_id,
        request_timeout_error_cls=RuntimeServices.RequestTimeoutError,
    )

    # ------------------------------------------------------------------
    # LangGraph agent (feature-flagged)
    # ------------------------------------------------------------------
    agent_app = None
    langchain_tools_by_name: dict[str, Any] = {}
    langchain_model_with_tools = None

    if config.use_langgraph:
        logger.info("LangGraph mode ENABLED — building agent graph")

        from agent_host.adapters.langchain.llm import LangChainLLMAdapter
        from agent_host.adapters.langchain.tool_factory import build_langchain_tools
        from agent_host.adapters.langchain.checkpointer import EncryptedCheckpointSaver
        from agent_host.core.graph import build_agent_graph

        # 1. Create LangChain LLM
        langchain_llm = LangChainLLMAdapter(
            api_key=config.gemini_api_key,
            model_name=config.model_name,
            max_retries=config.max_retries,
            use_vertexai=config.use_vertexai,
            vertex_project=config.vertex_project,
            vertex_location=config.vertex_location,
        )

        # 2. Wrap existing plugins as LangChain tools
        langchain_tools = build_langchain_tools(
            sync_plugins=[p for p in tool_executor._plugins.values()],
            note_plugins={
                name: plugin for name, plugin in _async_plugins.items()
                if name in ("manage_notes", "generate_image")
            },
            screen_plugin=_async_plugins.get("read_screen"),
        )

        # 3. Bind tools to model
        langchain_model_with_tools = langchain_llm.bind_tools(langchain_tools)
        langchain_tools_by_name = {tool.name: tool for tool in langchain_tools}

        # 4. Create encrypted checkpointer
        checkpointer = None
        if config.langgraph_checkpoint_enabled:
            checkpointer = EncryptedCheckpointSaver(
                db_path=str(memory_manager.store.db_path),
                master_box=memory_manager.store._master_box,
                session_box_factory=memory_manager.store._session_box,
            )

        # 5. Build the graph
        agent_app = build_agent_graph(
            checkpointer=checkpointer,
        )

        logger.info("LangGraph agent graph compiled successfully")
    else:
        logger.info("LangGraph mode DISABLED — using legacy PromptOrchestrator")

    # ------------------------------------------------------------------
    # Infrastructure handlers
    # ------------------------------------------------------------------
    plan_mode_nlp_state: dict[str, Any] = {
        "ready": False,
        "error": None,
    }

    from agent_host.core.handlers.infrastructure import InfrastructureHandlers
    from agent_host.adapters.tools._path_security import normalize_user_path

    infra = InfrastructureHandlers(
        runtime=runtime,
        orchestrator=orchestrator,
        tool_executor=tool_executor,
        gemini_client=gemini_client,
        audit_logger=audit_logger,
        config=config,
        server=server,
        ipc_bridge=ipc_bridge,
        memory_manager=memory_manager,
        tools=tools,
        base_system_instruction=base_system_instruction,
        active_prompt_tasks=active_prompt_tasks,
        cancelled_prompt_requests=cancelled_prompt_requests,
        client_prompt_index=client_prompt_index,
        pending_tool_confirmations=pending_tool_confirmations,
        pending_screen_captures=pending_screen_captures,
        pending_tool_proxies=pending_tool_proxies,
        device_registry=device_registry,
        db_timeout_seconds=db_timeout_seconds,
        confirmation_timeout_seconds=confirmation_timeout_seconds,
        tool_timeout_seconds=tool_timeout_seconds,
        model_timeout_seconds=model_timeout_seconds,
        deep_think_model_timeout_multiplier=deep_think_model_timeout_multiplier,
        teacher_model_timeout_multiplier=teacher_model_timeout_multiplier,
        continuation_model_timeout_multiplier=continuation_model_timeout_multiplier,
        model_timeout_max_seconds=model_timeout_max_seconds,
        prompt_timeout_seconds=prompt_timeout_seconds,
        prompt_timeout_max_seconds=prompt_timeout_max_seconds,
        plan_mode_nlp_state=plan_mode_nlp_state,
        normalize_path_fn=normalize_user_path,
    )

    # ------------------------------------------------------------------
    # Use case instances (session / memory / notes / models handlers)
    # ------------------------------------------------------------------
    from agent_host.core.use_cases.manage_session import SessionUseCases
    from agent_host.core.use_cases.manage_notes import NotesUseCases
    from agent_host.core.use_cases.manage_memory import MemoryUseCases
    from agent_host.core.use_cases.manage_models import ModelsUseCases

    session_uc = SessionUseCases(
        memory_manager=memory_manager,
        ipc_bridge=ipc_bridge,
        run_blocking=runtime.run_blocking_with_timeout,
        db_timeout_seconds=db_timeout_seconds,
        audit_logger=audit_logger,
        event_bus=event_bus,
    )
    notes_uc = NotesUseCases(
        memory_manager=memory_manager,
        ipc_bridge=ipc_bridge,
        run_blocking=runtime.run_blocking_with_timeout,
        db_timeout_seconds=db_timeout_seconds,
        broadcast_session_refresh=runtime.broadcast_session_refresh,
        event_bus=event_bus,
    )
    memory_uc = MemoryUseCases(
        memory_manager=memory_manager,
        ipc_bridge=ipc_bridge,
        run_blocking=runtime.run_blocking_with_timeout,
        db_timeout_seconds=db_timeout_seconds,
        broadcast_session_refresh=runtime.broadcast_session_refresh,
        event_bus=event_bus,
    )
    models_uc = ModelsUseCases(
        gemini_client=gemini_client,
        format_exception_message=_format_exception_message,
    )

    # ------------------------------------------------------------------
    # Audit event subscriber (event bus → audit trail)
    # ------------------------------------------------------------------
    from agent_host.core.subscribers.audit_subscriber import AuditEventSubscriber
    audit_subscriber = AuditEventSubscriber(audit_logger)
    audit_subscriber.register(event_bus)

    # ------------------------------------------------------------------
    # Hot reload manager
    # ------------------------------------------------------------------
    reload_manager = init_reload_manager(
        watch_dir=Path(__file__).parent,
        poll_interval=2.0,
        auto_watch=True,
    )

    def on_reload_complete(event: ReloadEvent) -> None:
        """Callback when hot reload completes - notify all clients."""
        logger.info(f"Hot reload event: {event.trigger}, success={event.success}")

    reload_manager.on_reload(on_reload_complete)

    # ------------------------------------------------------------------
    # Client disconnect handler
    # ------------------------------------------------------------------
    server.set_disconnect_handler(infra.handle_client_disconnect)

    # ------------------------------------------------------------------
    # Reload and version handlers (depend on reload_manager, kept as closures)
    # ------------------------------------------------------------------
    async def handle_reload(request: IncomingRequest, client: ClientConnection) -> None:
        """Handles reload requests from the SwiftUI frontend."""
        request_id = request.id
        trigger = request.params.get("trigger", "ipc")

        logger.info(f"Reload requested via IPC (trigger: {trigger})")

        if not is_hot_reload_enabled():
            await client.send(
                ErrorMessage.invalid_request(
                    request_id,
                    "Hot reload is disabled in this environment",
                ).to_bytes()
            )
            return

        started_msg = SystemMessage.reload_started(request_id, trigger)
        await client.send(started_msg.to_bytes())

        event = reload_manager.reload_modules(trigger=trigger)

        complete_msg = SystemMessage.reload_complete(
            request_id,
            success=event.success,
            new_version=reload_manager.version,
            error=event.error,
        )
        await client.send(complete_msg.to_bytes())

        if event.success:
            logger.info(f"Reload complete. New version: {reload_manager.version}")
        else:
            logger.error(f"Reload failed: {event.error}")

    async def handle_version(request: IncomingRequest, client: ClientConnection) -> None:
        """Handles version requests - returns protocol and code version."""
        version_msg = SystemMessage.version_info(
            request.id,
            protocol_version=PROTOCOL_VERSION,
            code_version=reload_manager.version,
            features=[
                "auth.hello",
                "device.register",
                "prompt",
                "prompt.execution_mode",
                "prompt.input_paths",
                "cancel",
                "tool.confirm",
                "ipc.ack",
                "tool.execute_response",
                "screen.capture_response",
                "ping",
                "reload",
                "version",
                "session.create",
                "session.list",
                "session.list_since",
                "session.history",
                "session.history_page",
                "models.list",
                "session.set_mode",
                "session.rename",
                "session.delete",
                "session.delete_many",
                "memory.list",
                "memory.delete",
                "notes.list",
                "notes.create",
                "notes.update",
                "notes.delete",
                "notes.get_image",
                "notes.list_versions",
                "system.session_events",
                "system.notes_events",
                "system.memory_events",
            ],
        )
        await client.send(version_msg.to_bytes())

    async def handle_ipc_ack(request: IncomingRequest, client: ClientConnection) -> None:
        """Record frontend acknowledgement for an outbound message."""
        message_id = request.params.get("message_id")
        if not isinstance(message_id, str) or not message_id.strip():
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "Missing message_id for ipc.ack",
                ).to_bytes()
            )
            return
        acked = ipc_bridge.ack_message(message_id.strip())
        await client.send(
            ResultMessage.create(
                request.id,
                json.dumps({"acked": acked, "message_id": message_id.strip()}),
            ).to_bytes()
        )

    # ------------------------------------------------------------------
    # LangGraph prompt handler (alternative to infra.handle_prompt)
    # ------------------------------------------------------------------
    async def handle_prompt_langgraph(request: IncomingRequest, client: ClientConnection) -> None:
        """Handle prompt requests using the LangGraph agent graph."""
        from agent_host.adapters.langchain.streaming_bridge import IPCStreamingBridge as LGStreamingBridge
        from agent_host.contracts.types.domain import MemoryMode
        from agent_host.contracts.types.ipc_messages import StatusUpdate
        from agent_host.contracts.types.tool_context import (
            ImageToolContext,
            NoteToolContext,
            ScreenToolContext,
        )
        from agent_host.core.reliability import TimeoutBudget

        request_id = request.id
        params = request.params
        correlation_id = runtime.extract_correlation_id(request)
        context_tokens = set_request_context(
            correlation_id=correlation_id,
            request_id=request_id,
            method=request.method,
        )

        async def _send_invalid(message: str) -> None:
            await client.send(ErrorMessage.invalid_request(request_id, message).to_bytes())

        try:
            prompt_raw = params.get("prompt")
            model_raw = params.get("model")
            raw_session_id = params.get("session_id")
            session_id_provided = "session_id" in params
            memory_mode_provided = "memory_mode" in params
            execution_mode_provided = "execution_mode" in params
            verbosity_provided = "verbosity" in params
            presentation_style_provided = "presentation_style" in params
            stream_animation_style_provided = "stream_animation" in params
            deep_think_provided = "deep_think" in params
            browse_profile_provided = "browse_profile" in params
            input_paths_raw = params.get("input_paths")

            if not isinstance(prompt_raw, str) or not prompt_raw.strip():
                await _send_invalid("Missing 'prompt' parameter (must be a non-empty string)")
                return
            prompt = prompt_raw
            resolved_user_prompt = prompt_raw.strip()

            if "model" in params:
                if not isinstance(model_raw, str) or not model_raw.strip():
                    await _send_invalid("Invalid model: expected non-empty string")
                    return
                model = model_raw.strip()
            else:
                model = config.model_name

            existing_session = None
            if session_id_provided:
                if not isinstance(raw_session_id, str) or not raw_session_id.strip():
                    await _send_invalid("Invalid session_id")
                    return
                session_id = _normalize_session_id(raw_session_id, fallback="")
                if not session_id:
                    await _send_invalid("Invalid session_id")
                    return
                existing_session = await runtime.run_blocking_with_timeout(
                    label="db.get_session",
                    timeout_seconds=db_timeout_seconds,
                    func=memory_manager.get_session,
                    args=(session_id,),
                    request_id=request_id,
                    method=request.method,
                )
                if existing_session is None:
                    await _send_invalid(f"Unknown session_id: {session_id}")
                    return
            else:
                logger.warning(
                    "Prompt request missing session_id from client %s (request_id=%s)",
                    client.address,
                    request_id,
                )
                await _send_invalid(
                    "Missing required 'session_id' parameter. "
                    "Create a session via 'session.create' first."
                )
                return

            if memory_mode_provided:
                memory_mode = _parse_memory_mode_strict(params.get("memory_mode"))
                if memory_mode is None:
                    await _send_invalid(f"Invalid memory_mode: {params.get('memory_mode')}")
                    return
            elif existing_session is not None:
                memory_mode = existing_session.memory_mode
            else:
                memory_mode = MemoryMode.ON

            if verbosity_provided:
                verbosity_level = _parse_verbosity_level_strict(params.get("verbosity"))
                if verbosity_level is None:
                    await _send_invalid(
                        f"Invalid verbosity: {params.get('verbosity')} "
                        "(expected: low, medium, high, extra_high)"
                    )
                    return
            else:
                verbosity_level = _VERBOSITY_LEVEL_BY_NAME["medium"]

            if execution_mode_provided:
                execution_mode = _parse_execution_mode_strict(params.get("execution_mode"))
                if execution_mode is None:
                    await _send_invalid(
                        f"Invalid execution_mode: {params.get('execution_mode')} "
                        "(expected: direct, plan, teacher)"
                    )
                    return
            else:
                execution_mode = ExecutionMode.DIRECT

            plan_mode_nlp_ready = plan_mode_nlp_state.get("ready", False)
            plan_mode_nlp_error = plan_mode_nlp_state.get("error")
            if execution_mode == ExecutionMode.PLAN and not plan_mode_nlp_ready:
                if plan_mode_nlp_preload_task is not None and not plan_mode_nlp_preload_task.done():
                    try:
                        await asyncio.wait_for(
                            asyncio.shield(plan_mode_nlp_preload_task),
                            timeout=8.0,
                        )
                    except asyncio.TimeoutError:
                        await _send_invalid(
                            "Plan mode is unavailable: NLP classifier is still initializing."
                        )
                        return
                plan_mode_nlp_ready = plan_mode_nlp_state.get("ready", False)
                plan_mode_nlp_error = plan_mode_nlp_state.get("error")
                if not plan_mode_nlp_ready:
                    reason = plan_mode_nlp_error or "plan clarification classifier failed to initialize"
                    await _send_invalid(
                        "Plan mode is unavailable because NLP classifier startup failed: "
                        f"{reason}"
                    )
                    return

            if presentation_style_provided:
                presentation_style = _parse_presentation_style_strict(
                    params.get("presentation_style")
                )
                if presentation_style is None:
                    await _send_invalid(
                        f"Invalid presentation_style: {params.get('presentation_style')} "
                        "(expected: readable_pro, glass_editorial, dense_technical)"
                    )
                    return
            else:
                presentation_style = "readable_pro"

            if stream_animation_style_provided:
                stream_animation_style = _parse_stream_animation_style_strict(
                    params.get("stream_animation")
                )
                if stream_animation_style is None:
                    await _send_invalid(
                        f"Invalid stream_animation: {params.get('stream_animation')} "
                        "(expected: wave_reveal, typewriter_luxe, minimal_motion)"
                    )
                    return
            else:
                stream_animation_style = "wave_reveal"

            if deep_think_provided:
                deep_think = _parse_deep_think_flag_strict(params.get("deep_think"))
                if deep_think is None:
                    await _send_invalid("Invalid deep_think: expected boolean true or false")
                    return
            else:
                deep_think = False

            if browse_profile_provided:
                browse_profile = _parse_browse_profile_strict(params.get("browse_profile"))
                if browse_profile is None:
                    await _send_invalid(
                        f"Invalid browse_profile: {params.get('browse_profile')} "
                        "(expected: strict, standard, flexible)"
                    )
                    return
            else:
                browse_profile = "standard"

            if deep_think and not _model_supports_native_deep_think(model):
                await _send_invalid(
                    "Deep-think mode requires a reasoning-enabled model with native "
                    f"thinking controls (got '{model}'). Use Gemini 3 or Gemini 2.5."
                )
                return

            input_paths: list[str] = []
            if input_paths_raw is not None:
                if not isinstance(input_paths_raw, list):
                    await _send_invalid("Invalid input_paths: expected array of path strings")
                    return
                if len(input_paths_raw) > 100:
                    await _send_invalid("Too many input_paths: maximum is 100")
                    return
                seen_paths: set[str] = set()
                for idx, raw_path in enumerate(input_paths_raw):
                    if not isinstance(raw_path, str) or not raw_path.strip():
                        await _send_invalid(
                            f"Invalid input_paths[{idx}] (must be non-empty string)"
                        )
                        return
                    path_result = normalize_user_path(
                        raw_path,
                        allowed_roots=list(config.allowed_roots),
                        must_exist=True,
                    )
                    if not path_result.is_ok:
                        await _send_invalid(
                            f"Invalid input_paths[{idx}]: {path_result.error.message}"
                        )
                        return
                    normalized_str = str(path_result.unwrap())
                    if normalized_str in seen_paths:
                        continue
                    seen_paths.add(normalized_str)
                    input_paths.append(normalized_str)

            effective_model_timeout = _resolve_model_timeout_seconds(
                base_timeout_seconds=model_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                is_continuation=True,
                deep_think_multiplier=deep_think_model_timeout_multiplier,
                teacher_multiplier=teacher_model_timeout_multiplier,
                continuation_multiplier=continuation_model_timeout_multiplier,
                max_timeout_seconds=model_timeout_max_seconds,
            )
            effective_prompt_timeout_seconds = _resolve_prompt_timeout_seconds(
                base_timeout_seconds=prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=tool_timeout_seconds,
                deep_think=deep_think,
                execution_mode=execution_mode,
                max_timeout_seconds=prompt_timeout_max_seconds,
            )
            timeout_budget = TimeoutBudget(
                request_id=request_id,
                prompt_timeout_seconds=effective_prompt_timeout_seconds,
                model_timeout_seconds=effective_model_timeout,
                tool_timeout_seconds=tool_timeout_seconds,
                db_timeout_seconds=db_timeout_seconds,
                confirmation_timeout_seconds=confirmation_timeout_seconds,
                image_timeout_seconds=image_timeout_seconds,
            )

            if request_id in active_prompt_tasks and not active_prompt_tasks[request_id].done():
                await _send_invalid("A request with this id is already in progress")
                return

            async def _screen_send_status(rid: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=rid,
                    payload=StatusUpdate.capturing_screen(rid).to_bytes(),
                    require_in_flight=True,
                )

            async def _screen_send_capture_request(rid: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=rid,
                    payload=SystemMessage.lifecycle_event(
                        rid,
                        domain="device",
                        action="screen_capture_requested",
                        payload={"request_id": rid},
                    ).to_bytes(),
                    require_in_flight=True,
                )

            async def _teacher_send_status(detail: str) -> None:
                await ipc_bridge.send_request_message(
                    client=client,
                    request_id=request_id,
                    payload=StatusUpdate.thinking(request_id, str(detail)).to_bytes(),
                    require_in_flight=True,
                )

            note_tool_ctx = NoteToolContext(
                session_id=session_id,
                memory_manager=memory_manager,
                db_timeout_seconds=db_timeout_seconds,
                request_id=request_id,
                method=request.method,
                execution_mode=execution_mode,
                resolved_user_prompt=resolved_user_prompt,
                run_blocking=runtime.run_blocking_with_timeout,
                resolve_note_id=runtime.resolve_note_id,
            )
            image_tool_ctx = ImageToolContext(
                session_id=session_id,
                memory_manager=memory_manager,
                db_timeout_seconds=db_timeout_seconds,
                request_id=request_id,
                method=request.method,
                execution_mode=execution_mode,
                resolved_user_prompt=resolved_user_prompt,
                run_blocking=runtime.run_blocking_with_timeout,
                resolve_note_id=runtime.resolve_note_id,
                gemini_client=gemini_client,
                image_output_root=image_output_root,
                image_timeout_seconds=image_timeout_seconds,
                image_model_override=image_model_override,
                config_allowed_roots=list(config.allowed_roots),
            )
            screen_tool_ctx = ScreenToolContext(
                request_id=request_id,
                client_address=client.address,
                pending_screen_captures=pending_screen_captures,
                send_status=_screen_send_status,
                send_capture_request=_screen_send_capture_request,
                client_capabilities=runtime.client_capabilities_for,
                resolved_user_prompt=resolved_user_prompt,
                read_screen_ocr_max_chars=read_screen_ocr_max_chars,
                read_screen_ocr_max_lines=read_screen_ocr_max_lines,
            )
            mode_handler = _create_mode_handler(
                execution_mode,
                {
                    "is_followup": False,
                    "requires_unified_planning": False,
                    "discovery_budget": 0,
                    "allowed_tools": set(plan_mode_allowed_tools),
                    "memory_manager": memory_manager,
                    "send_status": _teacher_send_status,
                    "session_id": session_id,
                },
            )

            initial_state: dict[str, Any] = {
                "messages": [],
                "request_id": request_id,
                "session_id": session_id,
                "correlation_id": correlation_id,
                "client_address": getattr(client, "address", "unknown"),
                "user_prompt": resolved_user_prompt,
                "model_name": model,
                "execution_mode": execution_mode,
                "memory_mode": memory_mode,
                "verbosity_level": verbosity_level,
                "presentation_style": presentation_style,
                "stream_animation_style": stream_animation_style,
                "browse_profile": browse_profile,
                "deep_think": deep_think,
                "input_paths": input_paths,
                "system_instruction": "",
                "augmented_prompt": "",
                "context_bundle": {},
                "resolved_user_prompt": resolved_user_prompt,
                "chain_depth": 0,
                "max_chain_depth": max_tool_chain_depth,
                "final_response": "",
                "should_continue": True,
                "plan_id": "",
                "plan_approved": False,
                "plan_mode_auto_execute": False,
                "plan_mode_is_followup": False,
                "plan_mode_requires_unified_planning": False,
                "clarification_state": {},
                "clarification_round": 0,
                "clarification_context_block": "",
                "plan_mode_clarification_resolved_this_turn": False,
                "plan_mode_clarification_required": False,
                "discovery_budget": 0,
                "discovery_calls_made": 0,
                "plan_created_at": 0.0,
                "plan_mode_planner_used": False,
                "plan_mode_plan_produced": False,
                "plan_mode_alignment_retry_used": False,
                "plan_mode_post_clarification_retry_used": False,
                "plan_mode_nudge_used": False,
                "unified_planning_context_block": "",
                "session_learning_for_ranking": {},
                "global_learning_for_ranking": {},
                "current_tool_name": "",
                "current_tool_args": {},
                "tool_result": "",
                "pending_confirmation": False,
                "screen_capture_bytes": b"",
                "browse_web_called_this_turn": False,
                "live_web_audit_used": False,
                "teacher_note_captured": False,
                "teacher_completion_tools_used": [],
                "last_non_terminal_result_text": "",
                "last_non_terminal_result_payload": {},
                "error": "",
                "error_code": 0,
            }

            run_config: dict[str, Any] = {
                "configurable": {
                    "thread_id": session_id,
                    "ipc_bridge": ipc_bridge,
                    "memory_manager": memory_manager,
                    "audit_logger": audit_logger,
                    "event_bus": event_bus,
                    "runtime_services": runtime,
                    "gemini_client": gemini_client,
                    "client": client,
                    "request_id": request_id,
                    "method": request.method,
                    "model_with_tools": langchain_model_with_tools,
                    "tools_by_name": langchain_tools_by_name,
                    "base_system_instruction": base_system_instruction,
                    "mode_handler": mode_handler,
                    "note_tool_ctx": note_tool_ctx,
                    "image_tool_ctx": image_tool_ctx,
                    "screen_tool_ctx": screen_tool_ctx,
                    "destructive_tool_names": frozenset(destructive_tool_names),
                    "plan_mode_allowed_tools": frozenset(plan_mode_allowed_tools),
                    "model_timeout_seconds": effective_model_timeout,
                    "tool_timeout_seconds": tool_timeout_seconds,
                    "confirmation_timeout_seconds": confirmation_timeout_seconds,
                    "image_timeout_seconds": image_timeout_seconds,
                    "db_timeout_seconds": db_timeout_seconds,
                    "prompt_timeout_seconds": timeout_budget.prompt_timeout_seconds,
                    "timeout_budget": timeout_budget,
                    "deep_think_model_timeout_multiplier": deep_think_model_timeout_multiplier,
                    "teacher_model_timeout_multiplier": teacher_model_timeout_multiplier,
                    "continuation_model_timeout_multiplier": continuation_model_timeout_multiplier,
                    "model_timeout_max_seconds": model_timeout_max_seconds,
                }
            }

            bridge = LGStreamingBridge(
                ipc_bridge=ipc_bridge,
                client=client,
                request_id=request_id,
                stream_animation_style=stream_animation_style,
            )
            task_start_gate = asyncio.Event()

            async def _run_langgraph_with_timeout() -> None:
                await task_start_gate.wait()
                try:
                    async def _consume_graph() -> None:
                        if agent_app is None:
                            raise RuntimeError("LangGraph agent graph is not initialized")
                        event_stream = agent_app.astream_events(
                            initial_state,
                            config=run_config,
                            version="v2",
                        )
                        final_text = await bridge.consume_events(event_stream)
                        logger.info(
                            "LangGraph prompt completed: request_id=%s chars=%d",
                            request_id,
                            len(final_text),
                        )

                    await asyncio.wait_for(
                        _consume_graph(),
                        timeout=timeout_budget.prompt_timeout_seconds,
                    )
                except asyncio.TimeoutError:
                    timeout_data = {
                        "code": "prompt_timeout",
                        "request_id": request_id,
                        "phase": "prompt",
                        "operation": "prompt",
                        "timeout_seconds": round(float(timeout_budget.prompt_timeout_seconds), 3),
                        "elapsed_seconds": round(float(timeout_budget.prompt_timeout_seconds), 3),
                        "user_message": (
                            "The request exceeded the overall prompt timeout budget. "
                            "Your backend connection is still active, so you can retry."
                        ),
                    }
                    await ipc_bridge.send_request_error(
                        client=client,
                        request_id=request_id,
                        code=ErrorMessage.REQUEST_TIMEOUT,
                        message=str(timeout_data["user_message"]),
                        data=timeout_data,
                    )
                except asyncio.CancelledError:
                    logger.info("LangGraph prompt cancelled: request_id=%s", request_id)
                    raise
                except Exception:
                    logger.error(
                        "LangGraph prompt failed: request_id=%s",
                        request_id,
                        exc_info=True,
                    )
                    await ipc_bridge.send_request_error(
                        client=client,
                        request_id=request_id,
                        code=ErrorMessage.INTERNAL_ERROR,
                        message="LangGraph agent execution failed",
                    )

            task = asyncio.create_task(_run_langgraph_with_timeout())
            runtime.track_prompt_task(
                request_id,
                client,
                task,
                session_id=session_id,
                method=request.method,
                prompt_hash=hashlib.sha256(prompt.encode("utf-8")).hexdigest(),
                correlation_id=correlation_id,
            )
            task_start_gate.set()
        finally:
            reset_request_context(context_tokens)

    # ------------------------------------------------------------------
    # Register all handlers
    # ------------------------------------------------------------------
    if config.use_langgraph and agent_app is not None:
        server.register_handler("prompt", handle_prompt_langgraph)
        logger.info("Registered LangGraph prompt handler")
    else:
        server.register_handler("prompt", infra.handle_prompt)
        logger.info("Registered legacy prompt handler")
    server.register_handler("cancel", infra.handle_cancel)
    server.register_handler("ipc.ack", handle_ipc_ack)
    server.register_handler("tool.confirm", infra.handle_tool_confirm)
    server.register_handler("screen.capture_response", infra.handle_screen_capture)
    server.register_handler(
        "computer.capture_response", infra.handle_computer_capture_response
    )
    server.register_handler(
        "computer.execute_response", infra.handle_computer_execute_response
    )
    server.register_handler("computer.start", infra.handle_computer_start)
    server.register_handler("computer.stop", infra.handle_computer_stop)
    server.register_handler("computer.voice_frame", infra.handle_computer_voice_frame)
    server.register_handler("computer.voice_end", infra.handle_computer_voice_end)
    # Computer-use: the reasoner drives the CU loop THROUGH the existing Gemini
    # client (reuses its genai.Client/key/http options; calls the async
    # computer_use_generate) — no separate client or connection is created.
    from agent_host.computer_use.gemini_cu import GeminiComputerUseReasoner

    infra._gemini_cu = GeminiComputerUseReasoner(gemini_client)
    # Computer-use interception: the orchestrator drives the real session on a
    # `computer_use` tool call and answers the model with the real outcome —
    # the delegation marker must never reach the model (ambition doc §7).
    orchestrator.set_computer_use_launcher(infra.run_computer_session)
    server.register_handler("device.register", infra.handle_device_register)
    server.register_handler("tool.execute_response", infra.handle_tool_execute_response)
    server.register_handler("ping", infra.handle_ping)
    server.register_handler("system.diagnostics", infra.handle_system_diagnostics)
    server.register_handler("session.create", session_uc.handle_create)
    server.register_handler("session.list", session_uc.handle_list)
    server.register_handler("session.list_since", session_uc.handle_list_since)
    server.register_handler("session.history", session_uc.handle_history)
    server.register_handler("session.history_page", session_uc.handle_history_page)
    server.register_handler("models.list", models_uc.handle_list)
    server.register_handler("session.set_mode", session_uc.handle_set_mode)
    server.register_handler("session.rename", session_uc.handle_rename)
    server.register_handler("session.delete", session_uc.handle_delete)
    server.register_handler("session.delete_many", session_uc.handle_delete_many)
    server.register_handler("memory.list", memory_uc.handle_list)
    server.register_handler("memory.delete", memory_uc.handle_delete)
    server.register_handler("notes.list", notes_uc.handle_list)
    server.register_handler("notes.create", notes_uc.handle_create)
    server.register_handler("notes.update", notes_uc.handle_update)
    server.register_handler("notes.delete", notes_uc.handle_delete)
    server.register_handler("notes.get_image", notes_uc.handle_get_image)
    server.register_handler("notes.list_versions", notes_uc.handle_list_versions)
    server.register_handler("reload", handle_reload)
    server.register_handler("version", handle_version)

    startup_tool_health = tool_executor.get_health_status()
    unhealthy_tools = {
        name: details.get("error") or "health check failed"
        for name, details in startup_tool_health.items()
        if not details.get("ok")
    }
    startup_reliability = runtime_self_check.run_once()
    if unhealthy_tools:
        logger.error("Startup health gate failed for tools: %s", unhealthy_tools)
        return EXIT_CONFIG_ERROR
    if not startup_reliability.get("ok"):
        logger.error("Startup reliability health gate failed: %s", startup_reliability)
        return EXIT_CONFIG_ERROR

    async def _db_metrics_reporter() -> None:
        while True:
            await asyncio.sleep(max(1.0, db_metrics_interval_seconds))
            snapshot = get_db_metrics_snapshot()
            logger.info(
                "sqlite_metrics",
                extra={
                    "component": "db.metrics",
                    "method": "sqlite",
                    "duration_ms": None,
                    "error_type": None,
                    "error_message": None,
                    "metrics": snapshot,
                },
            )

    async def _runtime_self_check_reporter() -> None:
        while True:
            await asyncio.sleep(30.0)
            snapshot = runtime_self_check.run_once()
            logger.info(
                "runtime_self_check",
                extra={
                    "component": "runtime.self_check",
                    "method": "periodic",
                    "duration_ms": None,
                    "error_type": None,
                    "error_message": None,
                    "metrics": snapshot,
                },
            )

    async def _plan_mode_nlp_preload_worker() -> None:
        started = time.perf_counter()
        try:
            model_name = await asyncio.to_thread(_preload_plan_mode_nlp_classifier, logger)
            plan_mode_nlp_state["ready"] = True
            plan_mode_nlp_state["error"] = None
            logger.info(
                "Plan clarification classifier warmup complete",
                extra={
                    "component": "plan_mode_nlp_preload",
                    "method": "startup",
                    "duration_ms": None,
                    "error_type": None,
                    "error_message": None,
                    "model_name": model_name,
                },
            )
        except Exception as exc:
            plan_mode_nlp_state["ready"] = False
            plan_mode_nlp_state["error"] = _format_exception_message(
                exc,
                fallback="plan clarification classifier unavailable",
            )
            logger.error(
                "Plan clarification classifier warmup failed: %s",
                plan_mode_nlp_state["error"],
            )
        finally:
            preload_ms = (time.perf_counter() - started) * 1000.0
            logger.info(
                "plan_mode_nlp_preload_complete",
                extra={
                    "component": "plan_mode_nlp_preload",
                    "method": "startup",
                    "duration_ms": round(preload_ms, 3),
                    "error_type": None if plan_mode_nlp_state["ready"] else "RuntimeError",
                    "error_message": plan_mode_nlp_state["error"],
                },
            )

    # Start server
    try:
        socket_bind_started = time.perf_counter()
        await server.start()
        socket_bind_ms = (time.perf_counter() - socket_bind_started) * 1000.0
        logger.info(
            "ipc_socket_bound",
            extra={
                "component": "ipc.server",
                "method": "startup",
                "duration_ms": round(socket_bind_ms, 3),
                "error_type": None,
                "error_message": None,
            },
        )
        plan_mode_nlp_preload_task = asyncio.create_task(_plan_mode_nlp_preload_worker())
        infra.set_nlp_preload_task(plan_mode_nlp_preload_task)
        self_check_task = asyncio.create_task(_runtime_self_check_reporter())
        if db_metrics_enabled:
            db_metrics_task = asyncio.create_task(_db_metrics_reporter())
        
        # Start hot reload file watcher
        await reload_manager.start()
        
        print_info(f"IPC Server started on {server.endpoint_url}")
        print_info(f"Protocol version: {PROTOCOL_VERSION}")
        print_info(f"Code version: {reload_manager.version}")
        if is_hot_reload_enabled():
            print_info("Hot reload enabled - code changes will be auto-detected")
        else:
            print_info("Hot reload disabled (set AI_AGENT_ENV=development to enable)")
        print_info("Press Ctrl+C to stop...")

        # Install signal handlers so SIGTERM/SIGINT trigger clean shutdown
        # through the finally block (cancel tasks, flush audit log, close DB).
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, lambda: asyncio.ensure_future(server.stop()))

        # Wait for shutdown signal
        try:
            await server.serve_forever()
        except asyncio.CancelledError:
            pass
    
    finally:
        # Cancel any in-flight prompt tasks before shutdown.
        if plan_mode_nlp_preload_task is not None:
            plan_mode_nlp_preload_task.cancel()
            await asyncio.gather(plan_mode_nlp_preload_task, return_exceptions=True)
        if db_metrics_task is not None:
            db_metrics_task.cancel()
            await asyncio.gather(db_metrics_task, return_exceptions=True)
        if self_check_task is not None:
            self_check_task.cancel()
            await asyncio.gather(self_check_task, return_exceptions=True)
        for task in list(active_prompt_tasks.values()):
            if not task.done():
                task.cancel()
        if active_prompt_tasks:
            await asyncio.gather(*active_prompt_tasks.values(), return_exceptions=True)
        await reload_manager.stop()
        await server.stop()
        if audit_logger:
            try:
                audit_logger.log_event(
                    EventType.SHUTDOWN,
                    {
                        "mode": "ipc_server",
                    },
                )
            except AuditLogError as e:
                logger.warning("Failed to write audit shutdown event: %s", e)
        print_info("IPC Server stopped")
    
    return EXIT_SUCCESS


def main(args: list[str] | None = None) -> int:
    """Main entry point for the CLI.
    
    Args:
        args: Command line arguments. If None, uses sys.argv.
    
    Returns:
        Exit code (0 for success, non-zero for errors).
    """
    # Load environment variables from .env file (if exists)
    load_dotenv()
    
    parser = create_argument_parser()
    parsed_args = parser.parse_args(args)
    
    # Setup logging
    setup_logging(parsed_args.verbose)
    logger = logging.getLogger(__name__)
    
    no_color = parsed_args.no_color
    
    # Step 1: Load configuration from environment
    try:
        config = Config.from_env()
        logger.debug("Configuration loaded successfully")
    except ConfigurationError as e:
        print_error(f"Configuration error: {e}", no_color)
        return EXIT_CONFIG_ERROR
    
    # Handle dry run mode
    if parsed_args.dry_run:
        run_dry_run(config, no_color)
        return EXIT_SUCCESS
    
    # Handle server mode
    if parsed_args.server:
        return asyncio.run(
            run_server(
                config,
                host=parsed_args.host,
                port=parsed_args.port,
                verbose=parsed_args.verbose,
            )
        )
    
    # For CLI mode, prompt is required
    if not parsed_args.prompt:
        print_error("prompt is required for CLI mode. Use --server for IPC mode.", no_color)
        return EXIT_CONFIG_ERROR
    
    # Step 2: Load schemas and create validator
    try:
        validator = SchemaValidator(config.schemas_dir)
        tools = validator.get_all_tools_for_gemini()
        logger.debug(f"Loaded {len(tools)} tool schemas")
    except SchemaLoadError as e:
        print_error(f"Schema loading error: {e}", no_color)
        return EXIT_CONFIG_ERROR
    
    if not tools:
        print_error("No tool schemas found in schemas directory", no_color)
        return EXIT_CONFIG_ERROR

    try:
        migration_result = run_preflight_migration(config.memory_root)
        if migration_result.already_migrated:
            logger.info(
                "Memory preflight migration already completed (marker=%s)",
                migration_result.marker_path,
            )
        else:
            logger.info(
                "Memory preflight migration completed (upgraded_hmac_rows=%s removed_ghost_sessions=%s backup=%s marker=%s)",
                migration_result.upgraded_hmac_rows,
                migration_result.removed_ghost_sessions,
                migration_result.backup_path,
                migration_result.marker_path,
            )
    except MemoryMigrationError as e:
        print_error(f"Strict memory migration failed: {e}", no_color)
        return EXIT_CONFIG_ERROR

    try:
        memory_manager = MemoryManager(config.memory_root)
        logger.debug("Memory manager initialized")
    except Exception as e:
        print_error(f"Memory manager initialization failed: {e}", no_color)
        return EXIT_CONFIG_ERROR

    try:
        from agent_host.adapters.tools.create_directory import CreateDirectoryPlugin
        from agent_host.adapters.tools.open_item import OpenItemPlugin
        from agent_host.adapters.tools.read_document import ReadDocumentPlugin
        from agent_host.adapters.tools.planner import PlannerPlugin
        from agent_host.adapters.tools.plan_ops import PlanOpsPlugin
        from agent_host.adapters.tools.apply_ops import ApplyOpsPlugin
        from agent_host.adapters.tools.browse_web import BrowseWebPlugin
        from agent_host.adapters.tools.search_files import SearchFilesPlugin
        from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
        from agent_host.planning import UnifiedPlanningEngine

        cli_plan_store = InMemoryPlanStore()
        cli_planner_engine = UnifiedPlanningEngine()
        cli_roots = [root.expanduser().resolve(strict=False) for root in config.allowed_roots]
        cli_roots = list(dict.fromkeys(cli_roots))

        cli_plugins = []
        cli_plugin_specs: list[tuple[Any, dict[str, Any]]] = [
            (CreateDirectoryPlugin, {"allowed_roots": cli_roots}),
            (OpenItemPlugin, {"allowed_roots": cli_roots, "enable": config.enable_open_item}),
            (ReadDocumentPlugin, {"allowed_roots": cli_roots}),
            (PlannerPlugin, {"planner_engine": cli_planner_engine, "plan_store": cli_plan_store, "allowed_roots": cli_roots}),
            (PlanOpsPlugin, {"planner_engine": cli_planner_engine, "plan_store": cli_plan_store, "allowed_roots": cli_roots}),
            (ApplyOpsPlugin, {"plan_store": cli_plan_store, "allowed_roots": cli_roots, "enable_open_item": config.enable_open_item}),
            (BrowseWebPlugin, {}),
            (SearchFilesPlugin, {"allowed_roots": cli_roots, "search_scan_limit": max(200, int(config.search_scan_limit))}),
        ]
        for pcls, pkw in cli_plugin_specs:
            try:
                cli_plugins.append(pcls(**pkw))
            except Exception as exc:
                logger.error("Failed to create CLI plugin %s: %s", pcls.__name__, exc)

        tool_executor = ToolExecutor(plugins=cli_plugins)
        logger.debug("Tool executor initialized")
    except Exception as e:
        print_error(f"Tool executor initialization failed: {e}", no_color)
        return EXIT_CONFIG_ERROR
    
    # Step 3: Initialize audit logger
    try:
        audit_logger = AuditLogger(config.audit_log_path)
        audit_include_prompt = bool(getattr(config, "audit_include_prompt", False))
        startup_payload: dict[str, object] = {
            "model": config.model_name or "<auto-resolve-from-live-catalog>",
            "tools_count": len(tools),
            "mode": "cli",
            "prompt_present": bool(parsed_args.prompt),
            "prompt_chars": len(parsed_args.prompt),
        }
        if audit_include_prompt:
            startup_payload["prompt"] = parsed_args.prompt
        audit_logger.log_event(EventType.STARTUP, startup_payload)
        logger.debug("Audit logger initialized")
    except AuditLogError as e:
        print_error(f"Audit logging initialization failed: {e}", no_color)
        return EXIT_CONFIG_ERROR
    
    # Step 4: Initialize Gemini client and send prompt
    try:
        client = GeminiClient(
            api_key=config.gemini_api_key,
            model_name=config.model_name,
            max_retries=config.max_retries,
            retry_delay=config.retry_delay,
            require_no_training=config.require_no_training,
            use_vertexai=config.use_vertexai,
            vertex_project=config.vertex_project,
            vertex_location=config.vertex_location,
        )
        config.model_name = client.resolve_text_model(config.model_name or None)
        logger.debug("Gemini client initialized")

        # Wire semantic embedding service (second init site — CLI mode)
        try:
            embedding_client = getattr(client, "_client", client)
            embedding_service = EmbeddingService(embedding_client)
            memory_manager.set_embedding_service(embedding_service)
            logger.debug("Semantic embedding service initialized")
        except Exception as e:
            print_error(f"Embedding service initialization failed: {e}", no_color)
            if audit_logger:
                audit_logger.log_error("EMBEDDING_INIT_ERROR", str(e))
            return EXIT_CONFIG_ERROR

        base_system_instruction = build_system_prompt(tools)
        system_instruction = inject_model_identity(
            base_system_instruction, config.model_name
        )
        logger.debug(
            "System prompt loaded (%s chars, %s tools injected)",
            len(system_instruction),
            len(tools),
        )
        
        cli_memory_mode = _parse_memory_mode(os.environ.get("AI_AGENT_MEMORY_MODE"))
        raw_cli_session_id = os.environ.get("AI_AGENT_SESSION_ID")
        if raw_cli_session_id is not None:
            cli_session_id = _normalize_session_id(raw_cli_session_id, fallback="")
            if not cli_session_id:
                print_error("Invalid AI_AGENT_SESSION_ID", no_color)
                if audit_logger:
                    audit_logger.log_error("CLI_SESSION_ERROR", "Invalid AI_AGENT_SESSION_ID")
                return EXIT_CONFIG_ERROR
            if memory_manager.get_session(cli_session_id) is None:
                print_error(f"Unknown AI_AGENT_SESSION_ID: {cli_session_id}", no_color)
                if audit_logger:
                    audit_logger.log_error(
                        "CLI_SESSION_ERROR",
                        f"Unknown AI_AGENT_SESSION_ID: {cli_session_id}",
                    )
                return EXIT_CONFIG_ERROR
        else:
            cli_session = memory_manager.create_session(
                title=f"CLI {time.strftime('%Y-%m-%d %H:%M:%S')}",
                memory_mode=cli_memory_mode,
            )
            cli_session_id = cli_session.session_id
            logger.info("Created CLI memory session: %s", cli_session_id)
        prepared = memory_manager.prepare_prompt_context(
            session_id=cli_session_id,
            prompt=parsed_args.prompt,
            memory_mode=cli_memory_mode,
        )

        response = client.send_prompt_with_tools(
            prompt=prepared.augmented_prompt,
            tools=tools,
            system_instruction=system_instruction,
        )
        logger.debug("Received response from Gemini")
        
    except GeminiRateLimitError as e:
        print_error(f"Rate limit exceeded: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("RATE_LIMIT", str(e))
        return EXIT_API_ERROR
    except GeminiServerError as e:
        print_error(f"Server error: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("SERVER_ERROR", str(e))
        return EXIT_API_ERROR
    except GeminiAPIError as e:
        print_error(f"API error: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("API_ERROR", str(e))
        return EXIT_API_ERROR
    except GeminiClientError as e:
        print_error(f"Client error: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("CLIENT_ERROR", str(e))
        return EXIT_API_ERROR
    except SystemPromptLoadError as e:
        print_error(f"System prompt load error: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("PROMPT_LOAD_ERROR", str(e))
        return EXIT_CONFIG_ERROR
    
    # Step 5: Parse response for function call
    parser_instance = ToolCallParser()
    
    try:
        tool_call = parser_instance.parse_response(response)
    except MalformedResponseError as e:
        print_error(f"Failed to parse response: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("PARSE_ERROR", str(e))
        return EXIT_VALIDATION_ERROR
    
    if tool_call is None:
        # No function call in response - might be a text response
        if response.get("text"):
            raw_text = str(response["text"])
            rendered_text = (
                sanitize_user_visible_response(raw_text)
                if looks_like_json_payload(raw_text)
                else raw_text
            )
            memory_manager.record_interaction(
                session_id=cli_session_id,
                memory_mode=cli_memory_mode,
                user_prompt=parsed_args.prompt,
                assistant_response=rendered_text,
                model_name=config.model_name,
            )
            print_info("Gemini responded with text instead of a tool call:", no_color)
            print(rendered_text)
            if audit_logger:
                audit_logger.log_event(EventType.API_RESPONSE, {
                    "type": "text",
                    "text": rendered_text[:500],  # Truncate for log
                })
            return EXIT_SUCCESS
        else:
            print_error("No tool call or text response received", no_color)
            if audit_logger:
                audit_logger.log_error("NO_RESPONSE", "Empty response from Gemini")
            return EXIT_VALIDATION_ERROR
    
    # Step 6: Validate tool call against schema
    try:
        validator.validate_tool_call(tool_call.name, tool_call.arguments)
        logger.debug(f"Validation passed for tool: {tool_call.name}")
    except SchemaNotFoundError as e:
        print_error(f"Unknown tool: {e}", no_color)
        if audit_logger:
            audit_logger.log_error("UNKNOWN_TOOL", str(e), {
                "tool": tool_call.name,
                "arguments": tool_call.arguments,
            })
        return EXIT_VALIDATION_ERROR
    except ValidationFailedError as e:
        print_error(f"Validation failed: {e}", no_color)
        if audit_logger:
            audit_logger.log_validation_fail(
                tool_call.name,
                tool_call.arguments,
                e.errors,
            )
        return EXIT_VALIDATION_ERROR
    
    # Step 7: Log to audit log
    if audit_logger:
        audit_include_prompt = bool(getattr(config, "audit_include_prompt", False))
        audit_logger.log_tool_call(
            tool_name=tool_call.name,
            arguments=tool_call.arguments,
            user_prompt=parsed_args.prompt if audit_include_prompt else None,
            validated=True,
        )

    # Step 8: Execute tool call
    try:
        execution = tool_executor.execute(tool_call.name, tool_call.arguments)
    except ToolExecutionError as e:
        message = str(e)
        print_error(f"Tool execution failed: {message}", no_color)
        if audit_logger:
            audit_logger.log_error(
                "TOOL_EXECUTION_FAILED",
                message,
                {
                    "tool": tool_call.name,
                    "arguments": tool_call.arguments,
                },
            )
        memory_manager.record_interaction(
            session_id=cli_session_id,
            memory_mode=cli_memory_mode,
            user_prompt=parsed_args.prompt,
            assistant_response=f"Tool execution failed: {message}",
            model_name=config.model_name,
        )
        return EXIT_VALIDATION_ERROR

    if audit_logger:
        tool_result_summary: dict[str, Any] = {
            "tool": tool_call.name,
            "ok": bool(execution.get("ok")) if isinstance(execution, dict) else True,
        }
        if isinstance(execution, dict):
            for key in (
                "url",
                "final_url",
                "error_class",
                "status_code",
                "redirect_count",
                "compliance_policy_version",
                "anti_bot_provider",
                "anti_bot_confidence",
            ):
                if key in execution:
                    tool_result_summary[key] = execution.get(key)
            if "security_checks" in execution:
                tool_result_summary["security_checks"] = execution.get("security_checks")
            if "prompt_injection_risk" in execution:
                risk = execution.get("prompt_injection_risk") or {}
                if isinstance(risk, dict):
                    tool_result_summary["prompt_injection_risk_level"] = risk.get("risk_level")
                    tool_result_summary["prompt_injection_risk_score"] = risk.get("risk_score")
        audit_logger.log_event(EventType.TOOL_RESULT, tool_result_summary)

    execution_text, _ = _format_tool_execution_output(tool_call.name, execution)
    execution_json = json.dumps(execution, ensure_ascii=False)
    memory_manager.record_interaction(
        session_id=cli_session_id,
        memory_mode=cli_memory_mode,
        user_prompt=parsed_args.prompt,
        assistant_response=execution_text,
        model_name=config.model_name,
    )

    # Step 9: Display results
    print_success(f"Tool call executed: {tool_call.name}", no_color)
    print()
    print("Tool: " + tool_call.name)
    print("Arguments:")
    print(json.dumps(tool_call.arguments, indent=2))
    print("Execution:")
    print(execution_text)
    if execution_text != execution_json:
        print()
        print("Execution (JSON):")
        print(json.dumps(execution, indent=2, ensure_ascii=False))
    
    return EXIT_SUCCESS if execution.get("ok") else EXIT_VALIDATION_ERROR


def cli_main() -> NoReturn:
    """Entry point for CLI that exits with appropriate code.
    
    This function is intended for use as a console script entry point.
    """
    sys.exit(main())


if __name__ == "__main__":
    cli_main()
