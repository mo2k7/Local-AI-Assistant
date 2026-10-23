# LangChain + LangGraph Migration Plan

> **Historical.** LangChain, LangGraph and the unified-planning planner were removed in
> Lane B (2026-10-22). This plan describes an execution path that no longer exists; it is
> kept only as a record.

**Status:** Historical (superseded; was Draft)
**Created:** 2026-04-05
**Scope:** Full backend orchestration migration from custom architecture to LangChain/LangGraph
**Risk Level:** High (core orchestration rewrite)

---

## Table of Contents

1. [Goals & Non-Goals](#1-goals--non-goals)
2. [Architecture Overview: Before & After](#2-architecture-overview-before--after)
3. [Dependency Changes](#3-dependency-changes)
4. [Phase 1: LangChain Tool Adapters](#phase-1-langchain-tool-adapters)
5. [Phase 2: LangChain LLM Provider](#phase-2-langchain-llm-provider)
6. [Phase 3: LangGraph State Definition](#phase-3-langgraph-state-definition)
7. [Phase 4: Custom Encrypted Checkpointer](#phase-4-custom-encrypted-checkpointer)
8. [Phase 5: LangGraph Agent Graphs](#phase-5-langgraph-agent-graphs)
9. [Phase 6: Streaming Bridge (LangGraph -> IPC)](#phase-6-streaming-bridge-langgraph---ipc)
10. [Phase 7: Rewire main.py Bootstrap](#phase-7-rewire-mainpy-bootstrap)
11. [Phase 8: Testing & Validation](#phase-8-testing--validation)
12. [Complete File Manifest](#complete-file-manifest)
13. [Rollback Strategy](#rollback-strategy)
14. [Risk Register](#risk-register)

---

## 1. Goals & Non-Goals

### Goals
- Replace `PromptOrchestrator` with LangGraph `StateGraph` for declarative agent control flow
- Replace `GeminiAdapter`/`GeminiClient` with `ChatGoogleGenerativeAI` for multi-LLM flexibility
- Replace manual tool dispatch with LangChain `BaseTool` wrappers around existing plugins
- Gain checkpoint-based crash recovery for multi-step plan execution
- Gain `interrupt_before` for cleaner human-in-the-loop approval in Plan mode
- Enable future LLM swapping (Claude, GPT-4, local models) via LangChain abstractions
- Preserve 100% of existing security, encryption, audit, and IPC functionality

### Non-Goals
- Rewrite tool handler implementations (browse_web security stack, search_files, etc.)
- Change the SwiftUI frontend or IPC protocol
- Replace the encrypted memory store with LangGraph's default checkpointer
- Remove the event bus or audit logger
- Change the WebSocket JSON-RPC 2.0 protocol
- Migrate to LangServe or LangSmith (can be added later)

---

## 2. Architecture Overview: Before & After

### BEFORE (Current)

```
main.py
  -> GeminiClient (google-genai SDK direct)
  -> GeminiAdapter (implements LLMProvider protocol)
  -> PromptOrchestrator (23K-line monolith)
       -> tool_executor.execute()
       -> mode_handler_factory()
       -> memory_manager.prepare_prompt_context()
       -> ipc_bridge.send_request_message()
       -> streaming_handler.stream_words()
  -> IPCServer (WebSocket JSON-RPC 2.0) [STAYS]
  -> MemoryManager -> MemoryStore (AES-256-GCM SQLite) [STAYS]
  -> AuditLogger (HMAC chain JSONL) [STAYS]
  -> EventBus (in-memory pub/sub) [STAYS]
```

### AFTER (Migrated)

```
main.py
  -> ChatGoogleGenerativeAI (langchain-google-genai)
  -> LangChainToolAdapter[each plugin] (wraps existing ToolPlugin)
  -> AgentStateGraph (LangGraph StateGraph)
       -> DirectSubgraph   (replaces DirectModeHandler)
       -> PlanSubgraph     (replaces PlanModeHandler + clarification)
       -> TeacherSubgraph  (replaces TeacherModeHandler)
       -> ToolNode          (replaces tool_executor loop)
       -> EncryptedCheckpointer (wraps MemoryStore)
  -> IPCStreamingCallback (bridges astream_events -> IPC protocol)
  -> IPCServer (WebSocket JSON-RPC 2.0) [UNCHANGED]
  -> MemoryManager -> MemoryStore (AES-256-GCM SQLite) [UNCHANGED]
  -> AuditLogger (HMAC chain JSONL) [UNCHANGED]
  -> EventBus (in-memory pub/sub) [UNCHANGED]
```

### What Changes vs What Stays

| Component | Status | Notes |
|-----------|--------|-------|
| `contracts/ports/` | **STAYS** | All port protocols remain; add new `graph_port.py` |
| `contracts/types/` | **STAYS** | All domain types, IPC messages, events unchanged |
| `adapters/tools/*/plugin.py` | **STAYS** | All 11 tool plugins unchanged |
| `adapters/tools/*/handler.py` | **STAYS** | All handler implementations unchanged |
| `adapters/modes/` | **MODIFIED** | Handlers become LangGraph node functions |
| `adapters/llm/gemini_adapter.py` | **REPLACED** | By `langchain_llm_adapter.py` |
| `core/orchestrator.py` | **REPLACED** | By LangGraph `agent_graph.py` + subgraphs |
| `core/services/ipc_bridge.py` | **STAYS** | Unchanged |
| `core/services/runtime_services.py` | **STAYS** | Unchanged |
| `core/services/prompt_service.py` | **STAYS** | Unchanged |
| `core/handlers/infrastructure.py` | **MODIFIED** | Wire to graph.ainvoke() instead of orchestrator |
| `core/use_cases/` | **STAYS** | All use cases unchanged |
| `tools/executor.py` | **MODIFIED** | Simplified; LangGraph manages the loop |
| `tools/registry.py` | **STAYS** | Unchanged |
| `memory/` | **STAYS** | All memory code unchanged |
| `ipc/` | **STAYS** | Server, protocol, streaming unchanged |
| `gemini_client.py` | **KEPT** | Retained as fallback; new code uses langchain |
| `main.py` | **MODIFIED** | Rewire bootstrap to build graph |
| `system_prompt.py` | **STAYS** | Unchanged |
| `audit_logger.py` | **STAYS** | Unchanged |
| `config.py` | **MODIFIED** | Add LangChain-specific config fields |

---

## 3. Dependency Changes

### pyproject.toml additions

```toml
[tool.poetry.dependencies]
# --- NEW: LangChain ecosystem ---
langchain-core = "^0.3"            # Base abstractions (BaseTool, BaseChatModel, Runnables)
langchain-google-genai = "^2.1"    # ChatGoogleGenerativeAI provider
langgraph = "^0.4"                 # StateGraph, checkpointing, interrupt
langgraph-checkpoint = "^2.0"      # BaseCheckpointSaver for custom checkpointer

# --- KEEP ALL EXISTING ---
google-genai = "^1.59.0"           # Keep for embedding service + image generation
jsonschema = "^4.26.0"
python-dotenv = "^1.2.1"
cryptography = "^46.0.4"
unified-planning = "^1.2.0"
spacy = "^3.8.11"
beautifulsoup4 = "^4.13.0"
websockets = "^15.0.1"
```

### Why keep `google-genai`?
- `langchain-google-genai` wraps it internally but does NOT expose:
  - `embed_content()` for your custom embedding service
  - `generate_images()` for the generate_image tool
  - Raw `list_models()` with your custom sort/filter
- Keep `gemini_client.py` for these three use cases only

---

## Phase 1: LangChain Tool Adapters

**Goal:** Wrap all 11 existing `ToolPlugin`/`AsyncNoteToolPlugin`/`AsyncScreenToolPlugin` implementations as LangChain `BaseTool` subclasses without changing any handler code.

### 1.1 Create base wrapper

**New file:** `agent_host/adapters/langchain/tools.py`

```python
"""Wrap existing ToolPlugin instances as LangChain BaseTool subclasses."""

from __future__ import annotations

import logging
from typing import Any, Mapping, Type

from langchain_core.tools import BaseTool
from pydantic import BaseModel, Field

from agent_host.contracts.ports.tool import ToolPlugin
from agent_host.contracts.types.result import Success, Failure

logger = logging.getLogger(__name__)


def _build_pydantic_model(name: str, schema: dict[str, Any]) -> Type[BaseModel]:
    """Dynamically build a Pydantic model from a JSON Schema dict.

    LangChain requires an args_schema (Pydantic model) for structured tool calling.
    We convert the existing JSON Schema (used by Gemini function declarations)
    into a Pydantic BaseModel at tool registration time.
    """
    fields: dict[str, Any] = {}
    properties = schema.get("properties", {})
    required = set(schema.get("required", []))

    type_map = {
        "string": str,
        "integer": int,
        "number": float,
        "boolean": bool,
        "array": list,
        "object": dict,
    }

    for prop_name, prop_schema in properties.items():
        prop_type = type_map.get(prop_schema.get("type", "string"), str)
        description = prop_schema.get("description", "")

        if prop_name in required:
            fields[prop_name] = (prop_type, Field(description=description))
        else:
            default = prop_schema.get("default", None)
            fields[prop_name] = (
                prop_type | None,
                Field(default=default, description=description),
            )

    model = type(f"{name}Input", (BaseModel,), {"__annotations__": {k: v[0] for k, v in fields.items()}, **{k: v[1] for k, v in fields.items()}})
    return model


class LangChainToolAdapter(BaseTool):
    """Wraps an existing ToolPlugin as a LangChain BaseTool.

    Preserves:
    - The plugin's own rate limiting
    - The plugin's own error handling (Result[T])
    - The plugin's security boundaries (allowed_roots, etc.)

    Converts Result[T] -> str for LangChain's expected return type.
    """

    name: str = ""
    description: str = ""
    plugin: Any = None  # The wrapped ToolPlugin instance

    class Config:
        arbitrary_types_allowed = True

    @classmethod
    def from_plugin(cls, plugin: ToolPlugin) -> "LangChainToolAdapter":
        """Factory: wrap a ToolPlugin into a LangChain BaseTool."""
        instance = cls(
            name=plugin.name,
            description=plugin.description,
            plugin=plugin,
        )
        # Dynamically set args_schema from the plugin's JSON Schema
        instance.args_schema = _build_pydantic_model(plugin.name, plugin.input_schema)
        return instance

    def _run(self, **kwargs: Any) -> str:
        """Synchronous execution — delegates to plugin.execute()."""
        import json

        result = self.plugin.execute(kwargs)
        if isinstance(result, Success):
            return json.dumps(result.value, default=str)
        elif isinstance(result, Failure):
            error = result.error
            return json.dumps({
                "error": True,
                "code": getattr(error, "code", "INTERNAL"),
                "message": getattr(error, "message", str(error)),
                "retryable": getattr(error, "retryable", False),
            })
        # Fallback for unexpected return
        return json.dumps(result, default=str)

    async def _arun(self, **kwargs: Any) -> str:
        """Async execution — runs sync plugin in thread."""
        import asyncio
        return await asyncio.to_thread(self._run, **kwargs)
```

### 1.2 Create async tool wrappers for note/screen tools

**New file:** `agent_host/adapters/langchain/async_tools.py`

```python
"""Async LangChain tool wrappers for note, image, and screen tools.

These tools require per-request context (NoteToolContext, ImageToolContext,
ScreenToolContext) which is injected via LangGraph state, not at construction.
"""

from __future__ import annotations

import json
import logging
from typing import Any

from langchain_core.tools import BaseTool
from pydantic import Field

from agent_host.contracts.types.result import Success, Failure

logger = logging.getLogger(__name__)


class AsyncNoteToolAdapter(BaseTool):
    """Wraps AsyncNoteToolPlugin for LangChain.

    Context (NoteToolContext) is injected per-invocation via the
    `config` dict passed through LangGraph's RunnableConfig.
    """

    name: str = ""
    description: str = ""
    plugin: Any = None
    return_direct: bool = False

    class Config:
        arbitrary_types_allowed = True

    def _run(self, **kwargs: Any) -> str:
        raise NotImplementedError("Use async _arun()")

    async def _arun(self, *, config: dict | None = None, **kwargs: Any) -> str:
        ctx = (config or {}).get("configurable", {}).get("note_tool_ctx")
        if ctx is None:
            return json.dumps({"error": True, "message": "Missing NoteToolContext"})

        result = await self.plugin.execute(kwargs, ctx=ctx)
        if isinstance(result, Success):
            return json.dumps(result.value, default=str)
        elif isinstance(result, Failure):
            return json.dumps({
                "error": True,
                "message": getattr(result.error, "message", str(result.error)),
            })
        return json.dumps(result, default=str)


class AsyncScreenToolAdapter(BaseTool):
    """Wraps AsyncScreenToolPlugin for LangChain.

    Returns OCR text. The raw image bytes are stored in graph state
    for downstream consumption by the IPC bridge.
    """

    name: str = ""
    description: str = ""
    plugin: Any = None

    class Config:
        arbitrary_types_allowed = True

    def _run(self, **kwargs: Any) -> str:
        raise NotImplementedError("Use async _arun()")

    async def _arun(self, *, config: dict | None = None, **kwargs: Any) -> str:
        ctx = (config or {}).get("configurable", {}).get("screen_tool_ctx")
        if ctx is None:
            return json.dumps({"error": True, "message": "Missing ScreenToolContext"})

        result, image_bytes = await self.plugin.execute(kwargs, ctx=ctx)
        # Store image bytes in state via side-channel if needed
        if isinstance(result, Success):
            return json.dumps(result.value, default=str)
        elif isinstance(result, Failure):
            return json.dumps({
                "error": True,
                "message": getattr(result.error, "message", str(result.error)),
            })
        return json.dumps(result, default=str)
```

### 1.3 Create tool factory

**New file:** `agent_host/adapters/langchain/tool_factory.py`

```python
"""Factory to wrap all registered plugins into LangChain tools."""

from __future__ import annotations

from typing import Any, Sequence

from langchain_core.tools import BaseTool

from agent_host.adapters.langchain.tools import LangChainToolAdapter
from agent_host.adapters.langchain.async_tools import (
    AsyncNoteToolAdapter,
    AsyncScreenToolAdapter,
)
from agent_host.contracts.types.domain import NOTE_TOOL_NAMES


def build_langchain_tools(
    *,
    sync_plugins: Sequence[Any],
    note_plugins: dict[str, Any],
    screen_plugin: Any | None = None,
) -> list[BaseTool]:
    """Convert all existing plugins to LangChain BaseTool instances.

    Args:
        sync_plugins: Sequence of ToolPlugin instances (search_files, browse_web, etc.)
        note_plugins: Dict of name -> AsyncNoteToolPlugin (manage_notes, generate_image)
        screen_plugin: Optional AsyncScreenToolPlugin (read_screen)

    Returns:
        List of LangChain BaseTool instances ready for graph binding.
    """
    tools: list[BaseTool] = []

    # Wrap synchronous plugins
    for plugin in sync_plugins:
        tools.append(LangChainToolAdapter.from_plugin(plugin))

    # Wrap async note plugins
    for name, plugin in note_plugins.items():
        tools.append(AsyncNoteToolAdapter(
            name=plugin.name,
            description=plugin.description,
            plugin=plugin,
        ))

    # Wrap screen plugin
    if screen_plugin is not None:
        tools.append(AsyncScreenToolAdapter(
            name=screen_plugin.name,
            description=screen_plugin.description,
            plugin=screen_plugin,
        ))

    return tools
```

### 1.4 Migration steps

1. Create `agent_host/adapters/langchain/__init__.py` (empty)
2. Create the three files above
3. Write tests in `tests/unit/test_langchain_tool_adapters.py`:
   - Verify `LangChainToolAdapter.from_plugin()` produces valid `BaseTool`
   - Verify `_run()` correctly unwraps `Success`/`Failure`
   - Verify `_build_pydantic_model()` handles all JSON Schema types
   - Verify async adapters propagate context correctly
4. **No existing code changes yet** — this phase is purely additive

---

## Phase 2: LangChain LLM Provider

**Goal:** Replace `GeminiAdapter` with `ChatGoogleGenerativeAI` from `langchain-google-genai`. Keep `gemini_client.py` for embeddings and image generation only.

### 2.1 Create LangChain LLM adapter

**New file:** `agent_host/adapters/langchain/llm.py`

```python
"""LangChain LLM adapter wrapping ChatGoogleGenerativeAI.

Replaces GeminiAdapter for text generation and tool calling.
GeminiClient is RETAINED for:
  - embed_content() (embedding service)
  - generate_images() (generate_image tool)
  - list_models() with custom sort/filter
"""

from __future__ import annotations

import logging
import os
from typing import Any

from langchain_google_genai import ChatGoogleGenerativeAI
from langchain_core.messages import (
    BaseMessage,
    HumanMessage,
    AIMessage,
    SystemMessage,
    ToolMessage,
)

logger = logging.getLogger(__name__)


class LangChainLLMAdapter:
    """Manages ChatGoogleGenerativeAI lifecycle and model resolution.

    This adapter:
    - Creates the LangChain chat model with correct configuration
    - Handles Vertex AI vs API key routing
    - Binds tools to the model for function calling
    - Provides model resolution (inherits from existing GeminiClient logic)
    """

    def __init__(
        self,
        *,
        api_key: str,
        model_name: str,
        max_retries: int = 3,
        temperature: float = 0.7,
        use_vertexai: bool = False,
        vertex_project: str | None = None,
        vertex_location: str = "us-central1",
        max_output_tokens: int | None = None,
    ) -> None:
        self._model_name = model_name
        self._api_key = api_key

        # Build the base ChatGoogleGenerativeAI
        kwargs: dict[str, Any] = {
            "model": model_name,
            "max_retries": max_retries,
            "temperature": temperature,
        }

        if max_output_tokens:
            kwargs["max_output_tokens"] = max_output_tokens

        if use_vertexai:
            # Vertex AI uses ADC, not API key
            kwargs["project"] = vertex_project
            kwargs["location"] = vertex_location
        else:
            kwargs["google_api_key"] = api_key

        self._chat_model = ChatGoogleGenerativeAI(**kwargs)

    @property
    def chat_model(self) -> ChatGoogleGenerativeAI:
        """Access the underlying LangChain chat model."""
        return self._chat_model

    @property
    def model_name(self) -> str:
        return self._model_name

    def bind_tools(self, tools: list[Any]) -> Any:
        """Return chat model with tools bound for function calling.

        This is what gets passed to LangGraph nodes.
        """
        return self._chat_model.bind_tools(tools)

    def with_config(self, **kwargs: Any) -> "LangChainLLMAdapter":
        """Create a new adapter with overridden config (e.g. different model)."""
        return LangChainLLMAdapter(
            api_key=self._api_key,
            model_name=kwargs.get("model_name", self._model_name),
            max_retries=kwargs.get("max_retries", self._chat_model.max_retries),
            temperature=kwargs.get("temperature", self._chat_model.temperature),
        )
```

### 2.2 Message format conversion utility

**New file:** `agent_host/adapters/langchain/message_utils.py`

```python
"""Convert between LangChain message types and existing IPC message types."""

from __future__ import annotations

from typing import Any

from langchain_core.messages import (
    BaseMessage,
    HumanMessage,
    AIMessage,
    SystemMessage,
    ToolMessage,
)


def ipc_role_to_langchain(role: str, content: str) -> BaseMessage:
    """Convert IPC message role to LangChain message type."""
    if role == "user":
        return HumanMessage(content=content)
    elif role == "model" or role == "assistant":
        return AIMessage(content=content)
    elif role == "system":
        return SystemMessage(content=content)
    else:
        return HumanMessage(content=content)


def session_history_to_langchain(
    turns: list[tuple[str, str]],
) -> list[BaseMessage]:
    """Convert (role, content) tuples to LangChain messages."""
    messages = []
    for role, content in turns:
        messages.append(ipc_role_to_langchain(role, content))
    return messages


def langchain_to_ipc_content(message: AIMessage) -> str:
    """Extract text content from a LangChain AIMessage."""
    if isinstance(message.content, str):
        return message.content
    elif isinstance(message.content, list):
        # Multi-part content (text + tool calls)
        parts = []
        for part in message.content:
            if isinstance(part, str):
                parts.append(part)
            elif isinstance(part, dict) and part.get("type") == "text":
                parts.append(part["text"])
        return "\n".join(parts)
    return str(message.content)
```

### 2.3 Migration steps

1. Create the files above
2. Write tests: verify `ChatGoogleGenerativeAI` initializes, binds tools, generates
3. **Do NOT delete** `gemini_client.py` or `gemini_adapter.py` yet — they're still used
4. `gemini_client.py` continues to serve: `embed_content()`, `generate_images()`, `list_models()`, `resolve_text_model()`

---

## Phase 3: LangGraph State Definition

**Goal:** Define the `AgentState` TypedDict that flows through the graph, carrying all request-scoped context.

### 3.1 Create state definition

**New file:** `agent_host/core/graph/state.py`

```python
"""LangGraph agent state definition.

This TypedDict carries all request-scoped state through the graph.
It replaces the implicit state scattered across PromptOrchestrator's
local variables and closure captures.
"""

from __future__ import annotations

from typing import Any, Annotated
from typing_extensions import TypedDict

from langchain_core.messages import BaseMessage
from langgraph.graph import add_messages

from agent_host.contracts.types.domain import ExecutionMode, MemoryMode


class AgentState(TypedDict):
    """State flowing through the agent graph.

    Fields marked with `Annotated[..., add_messages]` use LangGraph's
    built-in message list reducer (appends, deduplicates by ID).
    """

    # --- Message history (LangGraph managed) ---
    messages: Annotated[list[BaseMessage], add_messages]

    # --- Request context (set once at entry, read-only thereafter) ---
    request_id: str
    session_id: str
    correlation_id: str
    client_address: str
    user_prompt: str
    model_name: str | None
    execution_mode: ExecutionMode
    memory_mode: MemoryMode
    verbosity_level: int
    presentation_style: str
    stream_animation_style: str
    browse_profile: str
    deep_think: bool
    input_paths: list[str]

    # --- Dynamic state (updated by nodes) ---
    system_instruction: str
    augmented_prompt: str
    context_bundle: Any  # MemoryContextBundle
    chain_depth: int
    max_chain_depth: int
    final_response: str
    should_continue: bool  # Controls the tool-call loop edge

    # --- Plan mode state ---
    plan_id: str | None
    plan_approved: bool
    clarification_state: Any | None  # Plan clarification context
    clarification_round: int
    discovery_budget: int

    # --- Tool execution state ---
    current_tool_name: str | None
    current_tool_args: dict[str, Any] | None
    tool_result: str | None
    pending_confirmation: bool  # Destructive tool waiting for user
    screen_capture_bytes: bytes | None  # From read_screen

    # --- Teacher mode state ---
    teacher_note_captured: bool

    # --- Error state ---
    error: str | None
    error_code: int | None
```

### 3.2 Create graph configuration schema

**New file:** `agent_host/core/graph/config.py`

```python
"""LangGraph RunnableConfig schema for per-request injectable dependencies.

These are NOT part of the checkpointed state — they are ephemeral,
request-scoped dependencies injected via config["configurable"].
"""

from __future__ import annotations

from typing import Any, TypedDict


class AgentConfigurable(TypedDict, total=False):
    """Injected via config={"configurable": {...}} on each graph invocation.

    These dependencies are NOT serialized into checkpoints.
    They are rebuilt per-request from the server's singletons.
    """

    # Thread ID for checkpointing (= session_id)
    thread_id: str

    # Service references (not serialized)
    ipc_bridge: Any          # IPCBridge instance
    memory_manager: Any      # MemoryManager instance
    audit_logger: Any        # AuditLogger instance
    event_bus: Any           # EventBus instance
    runtime_services: Any    # RuntimeServices instance
    gemini_client: Any       # GeminiClient (for embeddings/images only)
    streaming_handler: Any   # StreamingHandler factory

    # Per-request IPC context
    client: Any              # ClientConnection
    request_id: str

    # Tool contexts (built per-request by the entry node)
    note_tool_ctx: Any       # NoteToolContext
    image_tool_ctx: Any      # ImageToolContext
    screen_tool_ctx: Any     # ScreenToolContext

    # Mode handler config
    mode_handler: Any        # Constructed ModeHandler instance
```

---

## Phase 4: Custom Encrypted Checkpointer

**Goal:** Implement `BaseCheckpointSaver` backed by the existing `MemoryStore` with AES-256-GCM encryption, so LangGraph checkpoint data is encrypted at rest alongside session data.

### 4.1 Create encrypted checkpointer

**New file:** `agent_host/adapters/langchain/checkpointer.py`

```python
"""Encrypted checkpoint saver for LangGraph.

Wraps the existing MemoryStore's encryption (AES-256-GCM per-session DEK,
master key in macOS Keychain) to encrypt LangGraph checkpoint state at rest.

This ensures that LangGraph's state persistence inherits the same security
guarantees as the existing memory system.
"""

from __future__ import annotations

import json
import logging
import sqlite3
import threading
import time
from contextlib import contextmanager
from typing import Any, Iterator, Optional, Sequence

from langgraph.checkpoint.base import (
    BaseCheckpointSaver,
    Checkpoint,
    CheckpointMetadata,
    CheckpointTuple,
)
from langgraph.checkpoint.serde.jsonplus import JsonPlusSerializer

from agent_host.memory.crypto import CryptoBox

logger = logging.getLogger(__name__)


class EncryptedCheckpointSaver(BaseCheckpointSaver):
    """SQLite-backed checkpoint saver with AES-256-GCM encryption.

    Storage:
    - Uses a dedicated `checkpoints` table in the same SQLite DB as MemoryStore
    - Checkpoint data is encrypted with the session's DEK (data encryption key)
    - Falls back to master key if no session DEK exists

    Schema:
        checkpoints(
            thread_id TEXT,
            checkpoint_ns TEXT DEFAULT '',
            checkpoint_id TEXT,
            parent_checkpoint_id TEXT,
            data_enc TEXT,        -- AES-256-GCM encrypted JSON
            metadata_enc TEXT,    -- AES-256-GCM encrypted JSON
            created_at REAL,
            PRIMARY KEY (thread_id, checkpoint_ns, checkpoint_id)
        )

    Why custom instead of langgraph-checkpoint-sqlite?
    - langgraph-checkpoint-sqlite stores plaintext
    - Our memory system requires encryption at rest (compliance)
    - Per-session DEK means different sessions use different keys
    - HMAC integrity on checkpoint rows (tamper detection)
    """

    serde = JsonPlusSerializer()

    def __init__(
        self,
        *,
        db_path: str,
        master_box: CryptoBox,
        session_box_factory: Any,  # Callable[[str], CryptoBox]
    ) -> None:
        super().__init__()
        self._db_path = db_path
        self._master_box = master_box
        self._session_box_factory = session_box_factory
        self._lock = threading.Lock()
        self._ensure_schema()

    def _ensure_schema(self) -> None:
        with self._connect() as conn:
            conn.execute("""
                CREATE TABLE IF NOT EXISTS checkpoints (
                    thread_id TEXT NOT NULL,
                    checkpoint_ns TEXT NOT NULL DEFAULT '',
                    checkpoint_id TEXT NOT NULL,
                    parent_checkpoint_id TEXT,
                    data_enc TEXT NOT NULL,
                    metadata_enc TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    PRIMARY KEY (thread_id, checkpoint_ns, checkpoint_id)
                )
            """)
            conn.execute("""
                CREATE INDEX IF NOT EXISTS idx_checkpoints_thread
                ON checkpoints (thread_id, checkpoint_ns, created_at DESC)
            """)
            conn.commit()

    @contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(self._db_path, timeout=10.0)
        conn.execute("PRAGMA journal_mode=WAL")
        try:
            yield conn
        finally:
            conn.close()

    def _box_for_thread(self, thread_id: str) -> CryptoBox:
        """Get encryption box for a thread (session)."""
        try:
            return self._session_box_factory(thread_id)
        except Exception:
            return self._master_box

    def get_tuple(self, config: dict[str, Any]) -> Optional[CheckpointTuple]:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id = config["configurable"].get("checkpoint_id")

        with self._connect() as conn:
            if checkpoint_id:
                row = conn.execute(
                    """SELECT checkpoint_id, parent_checkpoint_id, data_enc,
                              metadata_enc, created_at
                       FROM checkpoints
                       WHERE thread_id = ? AND checkpoint_ns = ? AND checkpoint_id = ?""",
                    (thread_id, checkpoint_ns, checkpoint_id),
                ).fetchone()
            else:
                row = conn.execute(
                    """SELECT checkpoint_id, parent_checkpoint_id, data_enc,
                              metadata_enc, created_at
                       FROM checkpoints
                       WHERE thread_id = ? AND checkpoint_ns = ?
                       ORDER BY created_at DESC LIMIT 1""",
                    (thread_id, checkpoint_ns),
                ).fetchone()

            if row is None:
                return None

            box = self._box_for_thread(thread_id)
            checkpoint_data = json.loads(box.decrypt_text(row[2]))
            metadata = json.loads(box.decrypt_text(row[3]))

            checkpoint = self.serde.loads_typed((checkpoint_data["type"], checkpoint_data["data"]))
            return CheckpointTuple(
                config={
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": row[0],
                    }
                },
                checkpoint=checkpoint,
                metadata=metadata,
                parent_config={
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": row[1],
                    }
                } if row[1] else None,
            )

    def list(
        self,
        config: Optional[dict[str, Any]],
        *,
        filter: Optional[dict[str, Any]] = None,
        before: Optional[dict[str, Any]] = None,
        limit: Optional[int] = None,
    ) -> Iterator[CheckpointTuple]:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")

        query = """SELECT checkpoint_id, parent_checkpoint_id, data_enc,
                          metadata_enc, created_at
                   FROM checkpoints
                   WHERE thread_id = ? AND checkpoint_ns = ?"""
        params: list[Any] = [thread_id, checkpoint_ns]

        if before:
            before_id = before["configurable"]["checkpoint_id"]
            before_row = None
            with self._connect() as conn:
                before_row = conn.execute(
                    "SELECT created_at FROM checkpoints WHERE checkpoint_id = ?",
                    (before_id,),
                ).fetchone()
            if before_row:
                query += " AND created_at < ?"
                params.append(before_row[0])

        query += " ORDER BY created_at DESC"
        if limit:
            query += f" LIMIT {limit}"

        with self._connect() as conn:
            box = self._box_for_thread(thread_id)
            for row in conn.execute(query, params):
                checkpoint_data = json.loads(box.decrypt_text(row[2]))
                metadata = json.loads(box.decrypt_text(row[3]))
                checkpoint = self.serde.loads_typed(
                    (checkpoint_data["type"], checkpoint_data["data"])
                )
                yield CheckpointTuple(
                    config={
                        "configurable": {
                            "thread_id": thread_id,
                            "checkpoint_ns": checkpoint_ns,
                            "checkpoint_id": row[0],
                        }
                    },
                    checkpoint=checkpoint,
                    metadata=metadata,
                    parent_config={
                        "configurable": {
                            "thread_id": thread_id,
                            "checkpoint_ns": checkpoint_ns,
                            "checkpoint_id": row[1],
                        }
                    } if row[1] else None,
                )

    def put(
        self,
        config: dict[str, Any],
        checkpoint: Checkpoint,
        metadata: CheckpointMetadata,
        new_versions: Any,
    ) -> dict[str, Any]:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id = checkpoint["id"]
        parent_id = config["configurable"].get("checkpoint_id")

        box = self._box_for_thread(thread_id)

        # Serialize + encrypt
        type_str, data_bytes = self.serde.dumps_typed(checkpoint)
        encrypted_data = box.encrypt_text(json.dumps({
            "type": type_str,
            "data": data_bytes.decode() if isinstance(data_bytes, bytes) else data_bytes,
        }))
        encrypted_metadata = box.encrypt_text(json.dumps(metadata))

        with self._lock:
            with self._connect() as conn:
                conn.execute(
                    """INSERT OR REPLACE INTO checkpoints
                       (thread_id, checkpoint_ns, checkpoint_id,
                        parent_checkpoint_id, data_enc, metadata_enc, created_at)
                       VALUES (?, ?, ?, ?, ?, ?, ?)""",
                    (
                        thread_id,
                        checkpoint_ns,
                        checkpoint_id,
                        parent_id,
                        encrypted_data,
                        encrypted_metadata,
                        time.time(),
                    ),
                )
                conn.commit()

        return {
            "configurable": {
                "thread_id": thread_id,
                "checkpoint_ns": checkpoint_ns,
                "checkpoint_id": checkpoint_id,
            }
        }

    def put_writes(
        self,
        config: dict[str, Any],
        writes: Sequence[tuple[str, Any]],
        task_id: str,
    ) -> None:
        """Store intermediate writes. For now, no-op — full checkpoint on put()."""
        pass
```

### 4.2 Migration steps

1. Create the file above
2. Add `checkpoints` table migration to `agent_host/memory/migration.py`
3. Write tests:
   - `test_encrypted_checkpointer.py`: put/get/list with real encryption
   - Verify checkpoint data is actually encrypted in SQLite (read raw bytes)
   - Verify cross-session isolation (session A can't read session B's checkpoints)
4. No existing code changes

---

## Phase 5: LangGraph Agent Graphs

**Goal:** Build the `StateGraph` that replaces `PromptOrchestrator`. This is the core of the migration.

### 5.1 Graph topology

```
                    ┌─────────────────┐
                    │   entry_node    │  Prepare context, build system prompt,
                    │                 │  resolve mode, set initial state
                    └────────┬────────┘
                             │
                    ┌────────▼────────┐
                    │   route_mode    │  Conditional edge based on execution_mode
                    └──┬─────┬─────┬──┘
                       │     │     │
              ┌────────▼┐ ┌──▼───┐ ┌▼────────┐
              │ direct  │ │ plan │ │ teacher  │  Mode-specific system prompt
              │ _setup  │ │_setup│ │ _setup   │  injection + tool filtering
              └────┬────┘ └──┬───┘ └────┬─────┘
                   │         │          │
                   └─────────┼──────────┘
                             │
                    ┌────────▼────────┐
                    │   call_model    │  Invoke LLM with tools bound
                    └────────┬────────┘
                             │
                    ┌────────▼────────┐
                    │  route_response │  Check: tool call or final text?
                    └──┬──────────┬───┘
                       │          │
              ┌────────▼┐    ┌───▼──────────┐
              │ tool    │    │ final_response│  Record interaction,
              │ _node   │    │              │  send ResultMessage
              └────┬────┘    └──────────────┘
                   │
          ┌────────▼────────┐
          │ check_continue  │  chain_depth < max? tool needs continuation?
          └──┬──────────┬───┘
             │          │
        (continue)   (done)
             │          │
      ┌──────▼──┐  ┌───▼──────────┐
      │call_    │  │final_response │
      │model    │  │              │
      └─────────┘  └──────────────┘
```

### 5.2 Create graph builder

**New file:** `agent_host/core/graph/agent_graph.py`

```python
"""LangGraph agent graph — replaces PromptOrchestrator.

This module builds the compiled StateGraph that orchestrates the full
prompt-to-response flow, including:
- Mode routing (Direct/Plan/Teacher)
- Tool calling with chain depth limits
- Destructive tool confirmation (interrupt_before)
- Memory context preparation
- IPC status/streaming updates via callbacks
"""

from __future__ import annotations

import json
import logging
import time
from typing import Any

from langchain_core.messages import AIMessage, HumanMessage, SystemMessage, ToolMessage
from langgraph.graph import StateGraph, END
from langgraph.prebuilt import ToolNode

from agent_host.contracts.types.domain import ExecutionMode, MemoryMode
from agent_host.core.graph.state import AgentState
from agent_host.core.graph.config import AgentConfigurable

logger = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# Node functions
# ---------------------------------------------------------------------------

async def entry_node(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Prepare prompt context, build system instruction, initialize state.

    Replaces: PromptOrchestrator.process_prompt() lines 1-150
    (context preparation, system prompt injection, mode construction)
    """
    c: AgentConfigurable = config["configurable"]
    memory_manager = c["memory_manager"]
    ipc_bridge = c["ipc_bridge"]
    client = c["client"]
    request_id = c["request_id"]

    # Send initial status
    from agent_host.contracts.types.ipc_messages import StatusUpdate
    status = StatusUpdate.thinking()
    status.id = request_id
    await ipc_bridge.send_request_message(
        client=client, request_id=request_id,
        payload=status.to_bytes(), require_in_flight=False,
    )

    # Prepare memory context
    prepared = memory_manager.prepare_prompt_context(
        session_id=state["session_id"],
        prompt=state["user_prompt"],
        memory_mode=state["memory_mode"],
    )

    # Build system instruction
    from agent_host.system_prompt import inject_model_identity, build_device_context_block
    system_instruction = inject_model_identity(
        c.get("base_system_instruction", ""),
        state.get("model_name", ""),
        verbosity=state["verbosity_level"],
        presentation_style=state["presentation_style"],
        deep_think=state["deep_think"],
    )

    # Build messages list with system + augmented prompt
    messages = [
        SystemMessage(content=system_instruction),
        HumanMessage(content=prepared.augmented_prompt),
    ]

    return {
        "messages": messages,
        "system_instruction": system_instruction,
        "augmented_prompt": prepared.augmented_prompt,
        "context_bundle": prepared.context_bundle,
        "chain_depth": 0,
    }


async def direct_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Direct mode: no additional system prompt, all tools available."""
    return {}  # No state changes needed


async def plan_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Plan mode: inject planner system prompt, filter tools.

    Replaces: PlanModeHandler.get_system_prompt_addition() and
    PlanModeHandler.filter_active_tools()
    """
    c: AgentConfigurable = config["configurable"]
    mode_handler = c.get("mode_handler")

    if mode_handler:
        addition = mode_handler.get_system_prompt_addition()
        if addition:
            # Append plan mode instructions to system message
            system_msg = state["messages"][0]
            updated_system = SystemMessage(
                content=system_msg.content + "\n\n" + addition
            )
            return {"messages": [updated_system]}

    return {}


async def teacher_setup(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Teacher mode: inject educational system prompt."""
    c: AgentConfigurable = config["configurable"]
    mode_handler = c.get("mode_handler")

    if mode_handler:
        addition = mode_handler.get_system_prompt_addition()
        if addition:
            system_msg = state["messages"][0]
            updated_system = SystemMessage(
                content=system_msg.content + "\n\n" + addition
            )
            return {"messages": [updated_system]}

    return {}


async def call_model(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Invoke the LLM with tool bindings.

    Replaces: PromptOrchestrator's gemini_client.send_prompt_with_tools()
    and send_continuation() calls.
    """
    c: AgentConfigurable = config["configurable"]
    ipc_bridge = c["ipc_bridge"]
    client = c["client"]
    request_id = c["request_id"]

    # Send streaming status
    from agent_host.contracts.types.ipc_messages import StatusUpdate
    if state["chain_depth"] > 0:
        status = StatusUpdate.thinking()
    else:
        status = StatusUpdate.streaming()
    status.id = request_id
    await ipc_bridge.send_request_message(
        client=client, request_id=request_id,
        payload=status.to_bytes(), require_in_flight=False,
    )

    # Get the model with tools bound
    model_with_tools = c["model_with_tools"]
    response = await model_with_tools.ainvoke(state["messages"])

    return {
        "messages": [response],
        "chain_depth": state["chain_depth"] + 1,
    }


async def tool_node(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Execute tool calls from the last AI message.

    Replaces: PromptOrchestrator's tool execution block.
    Preserves:
    - Rate limiting (handled by plugin internals)
    - Schema validation (handled by LangChain tool binding)
    - Audit logging (via event bus)
    - IPC ToolCallNotification
    """
    c: AgentConfigurable = config["configurable"]
    ipc_bridge = c["ipc_bridge"]
    client = c["client"]
    request_id = c["request_id"]
    event_bus = c.get("event_bus")
    audit_logger = c.get("audit_logger")

    last_message = state["messages"][-1]
    if not isinstance(last_message, AIMessage) or not last_message.tool_calls:
        return {}

    tool_messages = []

    for tool_call in last_message.tool_calls:
        tool_name = tool_call["name"]
        tool_args = tool_call["args"]
        tool_call_id = tool_call["id"]

        # Send ToolCallNotification.executing via IPC
        from agent_host.contracts.types.ipc_messages import ToolCallNotification
        notif = ToolCallNotification.executing(
            request_id=request_id,
            name=tool_name,
            arguments=tool_args,
        )
        await ipc_bridge.send_request_message(
            client=client, request_id=request_id,
            payload=notif.to_bytes(), require_in_flight=False,
        )

        # Publish event
        if event_bus:
            from agent_host.contracts.types.events import ToolExecutionStarted
            event_bus.publish(ToolExecutionStarted(
                event_type="tool_execution_started",
                source="graph.tool_node",
                payload={"tool": tool_name, "arguments": tool_args},
            ))

        # Execute via the LangChain tool registry
        tools_by_name: dict[str, Any] = c.get("tools_by_name", {})
        tool = tools_by_name.get(tool_name)

        if tool is None:
            result_str = json.dumps({"error": True, "message": f"Unknown tool: {tool_name}"})
        else:
            try:
                result_str = await tool.ainvoke(
                    tool_args,
                    config=config,
                )
            except Exception as exc:
                logger.exception("Tool %s failed", tool_name)
                result_str = json.dumps({"error": True, "message": str(exc)})

        # Send ToolCallNotification.success/failed
        try:
            result_data = json.loads(result_str) if isinstance(result_str, str) else result_str
            is_error = isinstance(result_data, dict) and result_data.get("error")
        except (json.JSONDecodeError, TypeError):
            is_error = False

        if is_error:
            notif = ToolCallNotification.failed(
                request_id=request_id, name=tool_name,
                error=str(result_data.get("message", "Unknown error")),
            )
        else:
            notif = ToolCallNotification.success(
                request_id=request_id, name=tool_name,
                result=result_str[:500],
            )
        await ipc_bridge.send_request_message(
            client=client, request_id=request_id,
            payload=notif.to_bytes(), require_in_flight=False,
        )

        # Audit log
        if audit_logger:
            audit_logger.log_tool_call(tool_name, tool_args, result_str)

        # Publish completion event
        if event_bus:
            from agent_host.contracts.types.events import ToolExecutionCompleted
            event_bus.publish(ToolExecutionCompleted(
                event_type="tool_execution_completed",
                source="graph.tool_node",
                payload={"tool": tool_name, "ok": not is_error},
            ))

        tool_messages.append(
            ToolMessage(content=result_str, tool_call_id=tool_call_id)
        )

    return {"messages": tool_messages}


async def final_response(state: AgentState, config: dict[str, Any]) -> dict[str, Any]:
    """Send the final response to the client and record the interaction.

    Replaces: PromptOrchestrator's final ResultMessage + record_interaction.
    """
    c: AgentConfigurable = config["configurable"]
    ipc_bridge = c["ipc_bridge"]
    memory_manager = c["memory_manager"]
    client = c["client"]
    request_id = c["request_id"]

    # Extract final text from last AI message
    last_ai = None
    for msg in reversed(state["messages"]):
        if isinstance(msg, AIMessage):
            last_ai = msg
            break

    final_text = ""
    if last_ai:
        from agent_host.adapters.langchain.message_utils import langchain_to_ipc_content
        final_text = langchain_to_ipc_content(last_ai)

    # Sanitize response
    from agent_host.response_sanitizer import sanitize_user_visible_response
    final_text = sanitize_user_visible_response(final_text)

    # Send ResultMessage
    from agent_host.contracts.types.ipc_messages import ResultMessage, StatusUpdate
    result_msg = ResultMessage.create(
        request_id=request_id,
        content=final_text,
    )
    await ipc_bridge.send_request_message(
        client=client, request_id=request_id,
        payload=result_msg.to_bytes(), require_in_flight=False,
    )

    # Send complete status
    complete = StatusUpdate.complete()
    complete.id = request_id
    await ipc_bridge.send_request_message(
        client=client, request_id=request_id,
        payload=complete.to_bytes(), require_in_flight=False,
    )

    # Record interaction in memory
    memory_manager.record_interaction(
        session_id=state["session_id"],
        memory_mode=state["memory_mode"],
        user_prompt=state["user_prompt"],
        assistant_response=final_text,
        model_name=state.get("model_name", ""),
    )

    return {"final_response": final_text, "should_continue": False}


# ---------------------------------------------------------------------------
# Routing functions (conditional edges)
# ---------------------------------------------------------------------------

def route_mode(state: AgentState) -> str:
    """Route to mode-specific setup node."""
    mode = state["execution_mode"]
    if mode == ExecutionMode.PLAN:
        return "plan_setup"
    elif mode == ExecutionMode.TEACHER:
        return "teacher_setup"
    return "direct_setup"


def route_response(state: AgentState) -> str:
    """After model call: route to tool_node or final_response."""
    last_message = state["messages"][-1]
    if isinstance(last_message, AIMessage) and last_message.tool_calls:
        return "tool_node"
    return "final_response"


def check_continue(state: AgentState) -> str:
    """After tool execution: continue loop or finalize."""
    if state["chain_depth"] >= state["max_chain_depth"]:
        return "final_response"
    # Continue the agent loop — call model again with tool results
    return "call_model"


# ---------------------------------------------------------------------------
# Graph builder
# ---------------------------------------------------------------------------

def build_agent_graph(
    *,
    checkpointer: Any = None,
    interrupt_before: list[str] | None = None,
) -> Any:
    """Build and compile the agent StateGraph.

    Args:
        checkpointer: EncryptedCheckpointSaver instance for persistence
        interrupt_before: Node names to pause before (e.g. ["tool_node"]
                         for destructive tool confirmation)

    Returns:
        Compiled LangGraph application ready for .ainvoke() / .astream_events()
    """
    graph = StateGraph(AgentState)

    # Add nodes
    graph.add_node("entry_node", entry_node)
    graph.add_node("direct_setup", direct_setup)
    graph.add_node("plan_setup", plan_setup)
    graph.add_node("teacher_setup", teacher_setup)
    graph.add_node("call_model", call_model)
    graph.add_node("tool_node", tool_node)
    graph.add_node("final_response", final_response)

    # Entry point
    graph.set_entry_point("entry_node")

    # Edges
    graph.add_conditional_edges("entry_node", route_mode, {
        "direct_setup": "direct_setup",
        "plan_setup": "plan_setup",
        "teacher_setup": "teacher_setup",
    })

    # All mode setups lead to call_model
    graph.add_edge("direct_setup", "call_model")
    graph.add_edge("plan_setup", "call_model")
    graph.add_edge("teacher_setup", "call_model")

    # After model: route to tool or final
    graph.add_conditional_edges("call_model", route_response, {
        "tool_node": "tool_node",
        "final_response": "final_response",
    })

    # After tool: continue or finalize
    graph.add_conditional_edges("tool_node", check_continue, {
        "call_model": "call_model",
        "final_response": "final_response",
    })

    # Final response ends the graph
    graph.add_edge("final_response", END)

    # Compile with optional checkpointer and interrupts
    compile_kwargs: dict[str, Any] = {}
    if checkpointer:
        compile_kwargs["checkpointer"] = checkpointer
    if interrupt_before:
        compile_kwargs["interrupt_before"] = interrupt_before

    return graph.compile(**compile_kwargs)
```

### 5.3 Create destructive tool confirmation node

**New file:** `agent_host/core/graph/confirmation.py`

```python
"""Destructive tool confirmation via LangGraph interrupt.

When the model calls a destructive tool (apply_ops with delete, etc.),
the graph pauses before tool_node, sends a confirmation request to the
SwiftUI client via IPC, and resumes only when the user approves.

This replaces the manual Future-based confirmation in PromptOrchestrator.
"""

from __future__ import annotations

import json
from typing import Any

from langchain_core.messages import AIMessage

from agent_host.contracts.types.domain import NOTE_TOOL_NAMES


# Tools that require user confirmation before execution
DESTRUCTIVE_TOOLS: frozenset[str] = frozenset({
    "apply_ops",  # file move/copy/delete operations
})

# Operations within tools that are destructive
DESTRUCTIVE_OPS: frozenset[str] = frozenset({
    "delete", "trash", "move", "rename",
})


def requires_confirmation(state: dict[str, Any]) -> bool:
    """Check if the pending tool call requires user confirmation.

    Called by the graph's interrupt_before logic on tool_node.
    Returns True if the tool call is destructive and needs approval.
    """
    last_message = state.get("messages", [])[-1] if state.get("messages") else None
    if not isinstance(last_message, AIMessage) or not last_message.tool_calls:
        return False

    for tool_call in last_message.tool_calls:
        if tool_call["name"] in DESTRUCTIVE_TOOLS:
            return True

        # Check for destructive operations within tool arguments
        args = tool_call.get("args", {})
        action = args.get("action", "")
        if action in DESTRUCTIVE_OPS:
            return True

    return False
```

### 5.4 Create `__init__.py` for graph package

**New file:** `agent_host/core/graph/__init__.py`

```python
"""LangGraph agent graph package."""

from agent_host.core.graph.agent_graph import build_agent_graph
from agent_host.core.graph.state import AgentState

__all__ = ["build_agent_graph", "AgentState"]
```

---

## Phase 6: Streaming Bridge (LangGraph -> IPC)

**Goal:** Bridge LangGraph's `astream_events` to the existing IPC protocol so the SwiftUI frontend sees identical `StreamChunk`, `StatusUpdate`, and `ToolCallNotification` messages.

### 6.1 Create streaming bridge

**New file:** `agent_host/adapters/langchain/streaming_bridge.py`

```python
"""Bridge LangGraph astream_events to IPC WebSocket protocol.

Translates LangGraph's event stream into the existing IPC message types
(StreamChunk, StatusUpdate, ToolCallNotification) so the SwiftUI frontend
requires ZERO changes.

Event types from astream_events v2:
  - on_chat_model_start     -> StatusUpdate.streaming()
  - on_chat_model_stream    -> StreamChunk.chunk()
  - on_chat_model_end       -> StreamChunk.final()
  - on_tool_start           -> ToolCallNotification.executing()
  - on_tool_end             -> ToolCallNotification.success/failed()
  - on_chain_start/end      -> (filtered out)
"""

from __future__ import annotations

import json
import logging
from typing import Any, AsyncIterator

from agent_host.contracts.types.ipc_messages import (
    StatusUpdate,
    StreamChunk,
    ToolCallNotification,
)

logger = logging.getLogger(__name__)


class IPCStreamingBridge:
    """Consumes LangGraph astream_events and forwards to IPC client."""

    def __init__(
        self,
        *,
        ipc_bridge: Any,
        client: Any,
        request_id: str,
    ) -> None:
        self._ipc = ipc_bridge
        self._client = client
        self._request_id = request_id
        self._streaming_started = False
        self._accumulated_text = ""

    async def consume_events(self, event_stream: AsyncIterator[dict[str, Any]]) -> str:
        """Process all events from astream_events, forwarding to IPC.

        Returns the final accumulated response text.
        """
        async for event in event_stream:
            kind = event.get("event", "")
            data = event.get("data", {})

            if kind == "on_chat_model_start":
                await self._send_status(StatusUpdate.streaming())

            elif kind == "on_chat_model_stream":
                chunk_content = self._extract_chunk_text(data)
                if chunk_content:
                    self._accumulated_text += chunk_content
                    await self._send_stream_chunk(chunk_content)

            elif kind == "on_chat_model_end":
                await self._send_stream_done()

            elif kind == "on_tool_start":
                tool_name = data.get("input", {}).get("name", "unknown")
                tool_args = data.get("input", {}).get("args", {})
                notif = ToolCallNotification.executing(
                    request_id=self._request_id,
                    name=tool_name,
                    arguments=tool_args,
                )
                await self._send(notif.to_bytes())

            elif kind == "on_tool_end":
                output = data.get("output", "")
                tool_name = event.get("name", "unknown")
                try:
                    result = json.loads(output) if isinstance(output, str) else output
                    is_error = isinstance(result, dict) and result.get("error")
                except (json.JSONDecodeError, TypeError):
                    is_error = False

                if is_error:
                    notif = ToolCallNotification.failed(
                        request_id=self._request_id,
                        name=tool_name,
                        error=str(result.get("message", "")),
                    )
                else:
                    notif = ToolCallNotification.success(
                        request_id=self._request_id,
                        name=tool_name,
                        result=str(output)[:500],
                    )
                await self._send(notif.to_bytes())

        return self._accumulated_text

    def _extract_chunk_text(self, data: dict[str, Any]) -> str:
        """Extract text content from a streaming chunk."""
        chunk = data.get("chunk")
        if chunk is None:
            return ""
        content = getattr(chunk, "content", "")
        if isinstance(content, str):
            return content
        if isinstance(content, list):
            return "".join(
                part.get("text", "") if isinstance(part, dict) else str(part)
                for part in content
            )
        return str(content)

    async def _send_status(self, status: StatusUpdate) -> None:
        status.id = self._request_id
        await self._send(status.to_bytes())

    async def _send_stream_chunk(self, text: str) -> None:
        chunk = StreamChunk.chunk(request_id=self._request_id, delta=text)
        await self._send(chunk.to_bytes())

    async def _send_stream_done(self) -> None:
        done = StreamChunk.final(request_id=self._request_id)
        await self._send(done.to_bytes())

    async def _send(self, payload: bytes) -> None:
        await self._ipc.send_request_message(
            client=self._client,
            request_id=self._request_id,
            payload=payload,
            require_in_flight=False,
        )
```

---

## Phase 7: Rewire main.py Bootstrap

**Goal:** Modify `main.py` to build and wire the LangGraph agent graph instead of the `PromptOrchestrator`.

### 7.1 Changes to IPC Server mode bootstrap

**File:** `agent_host/main.py` — Modify the IPC server bootstrap section.

Replace the `PromptOrchestrator` instantiation block (currently ~lines 575-636) with:

```python
# --- NEW: Build LangGraph agent ---

# 1. Create LangChain LLM adapter
from agent_host.adapters.langchain.llm import LangChainLLMAdapter

langchain_llm = LangChainLLMAdapter(
    api_key=config.gemini_api_key,
    model_name=resolved_model_name,
    max_retries=config.max_retries,
    use_vertexai=config.use_vertexai,
    vertex_project=config.vertex_project,
    vertex_location=config.vertex_location,
)

# 2. Wrap existing plugins as LangChain tools
from agent_host.adapters.langchain.tool_factory import build_langchain_tools

langchain_tools = build_langchain_tools(
    sync_plugins=cli_plugins,
    note_plugins={
        "manage_notes": manage_notes_plugin,
        "generate_image": generate_image_plugin,
    },
    screen_plugin=read_screen_plugin,
)

# 3. Bind tools to model
model_with_tools = langchain_llm.bind_tools(langchain_tools)
tools_by_name = {tool.name: tool for tool in langchain_tools}

# 4. Create encrypted checkpointer
from agent_host.adapters.langchain.checkpointer import EncryptedCheckpointSaver

checkpointer = EncryptedCheckpointSaver(
    db_path=str(memory_manager.store.db_path),
    master_box=memory_manager.store._master_box,
    session_box_factory=memory_manager.store._session_box,
)

# 5. Build the agent graph
from agent_host.core.graph import build_agent_graph

agent_app = build_agent_graph(
    checkpointer=checkpointer,
    interrupt_before=["tool_node"],  # For destructive tool confirmation
)

# 6. Build the prompt handler that invokes the graph
async def handle_prompt(request, client, **kwargs):
    """IPC handler for 'prompt' method — invokes the LangGraph agent."""
    from agent_host.core.graph.state import AgentState
    from agent_host.adapters.langchain.streaming_bridge import IPCStreamingBridge

    # Parse request parameters (same as current)
    prompt = request.params.get("prompt", "")
    session_id = _normalize_session_id(request.params.get("session_id"))
    model = request.params.get("model")
    execution_mode = _parse_execution_mode(request.params.get("execution_mode"))
    memory_mode = _parse_memory_mode(request.params.get("memory_mode"))
    # ... (same parameter parsing as current)

    # Ensure session exists
    memory_manager.ensure_session(session_id, memory_mode=memory_mode)

    # Build initial state
    initial_state: AgentState = {
        "messages": [],
        "request_id": request.id,
        "session_id": session_id,
        "correlation_id": str(uuid.uuid4())[:16],
        "client_address": client.address,
        "user_prompt": prompt,
        "model_name": model or resolved_model_name,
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
        "context_bundle": None,
        "chain_depth": 0,
        "max_chain_depth": max_tool_chain_depth,
        "final_response": "",
        "should_continue": True,
        "plan_id": None,
        "plan_approved": False,
        "clarification_state": None,
        "clarification_round": 0,
        "discovery_budget": discovery_budget,
        "current_tool_name": None,
        "current_tool_args": None,
        "tool_result": None,
        "pending_confirmation": False,
        "screen_capture_bytes": None,
        "teacher_note_captured": False,
        "error": None,
        "error_code": None,
    }

    # Build per-request config
    run_config = {
        "configurable": {
            "thread_id": session_id,
            "ipc_bridge": ipc_bridge,
            "memory_manager": memory_manager,
            "audit_logger": audit_logger,
            "event_bus": event_bus,
            "runtime_services": runtime_services,
            "gemini_client": gemini_client,
            "client": client,
            "request_id": request.id,
            "model_with_tools": model_with_tools,
            "tools_by_name": tools_by_name,
            "base_system_instruction": base_system_instruction,
            "mode_handler": mode_handler_factory(execution_mode),
        }
    }

    # Stream events to IPC
    bridge = IPCStreamingBridge(
        ipc_bridge=ipc_bridge,
        client=client,
        request_id=request.id,
    )

    try:
        event_stream = agent_app.astream_events(
            initial_state,
            config=run_config,
            version="v2",
        )
        final_text = await bridge.consume_events(event_stream)
    except Exception as exc:
        logger.exception("Graph execution failed")
        from agent_host.contracts.types.ipc_messages import ErrorMessage
        await ipc_bridge.send_request_error(
            client, request.id, ErrorMessage.INTERNAL_ERROR,
            str(exc),
        )
```

### 7.2 Keep the existing prompt handler as fallback

During migration, keep the old `PromptOrchestrator` code behind a feature flag:

```python
# In config.py, add:
use_langgraph: bool = False  # Feature flag: set True to use LangGraph
```

```python
# In main.py handler registration:
if config.use_langgraph:
    server.register_handler("prompt", handle_prompt_langgraph)
else:
    server.register_handler("prompt", handle_prompt_legacy)
```

This allows A/B testing between old and new orchestration.

---

## Phase 8: Testing & Validation

### 8.1 Unit tests

**New files in `tests/unit/`:**

| Test File | Covers |
|-----------|--------|
| `test_langchain_tool_adapters.py` | `LangChainToolAdapter.from_plugin()`, `_run()`, `_arun()`, all 11 plugins |
| `test_langchain_async_tool_adapters.py` | `AsyncNoteToolAdapter`, `AsyncScreenToolAdapter` with context injection |
| `test_langchain_llm_adapter.py` | `LangChainLLMAdapter` initialization, `bind_tools()`, model override |
| `test_langchain_message_utils.py` | Role conversion, history conversion, content extraction |
| `test_encrypted_checkpointer.py` | `put()`, `get_tuple()`, `list()`, encryption verification, cross-session isolation |
| `test_agent_graph_structure.py` | Graph topology, node count, edge routing, conditional edges |
| `test_agent_graph_direct_mode.py` | End-to-end Direct mode: prompt -> response (mocked LLM) |
| `test_agent_graph_plan_mode.py` | Plan mode routing, clarification, approval interrupt |
| `test_agent_graph_teacher_mode.py` | Teacher mode routing, note capture |
| `test_agent_graph_tool_loop.py` | Tool chain loop, max depth, continuation |
| `test_streaming_bridge.py` | Event translation: astream_events -> IPC messages |
| `test_confirmation_node.py` | Destructive tool detection, interrupt behavior |

### 8.2 Integration tests

**New files in `tests/integration/`:**

| Test File | Covers |
|-----------|--------|
| `test_graph_ipc_roundtrip.py` | Graph -> IPC bridge -> verify WebSocket messages match old format |
| `test_graph_memory_integration.py` | Graph -> MemoryManager -> verify interactions recorded correctly |
| `test_graph_audit_integration.py` | Graph -> AuditLogger -> verify tool calls logged with HMAC chains |
| `test_graph_checkpoint_recovery.py` | Simulate crash mid-plan, resume from checkpoint |

### 8.3 Regression tests

- Run ALL existing tests in `tests/unit/` — they must pass without changes
- Run `tests/regression/` — behavior must be identical
- Run `tests/golden/` — output format must match

### 8.4 Parity testing strategy

```python
# In test_parity.py — run same prompt through both paths and compare:
async def test_parity_direct_mode():
    prompt = "Search for all PDF files in ~/Documents"

    # Old path
    old_result = await old_orchestrator.process_prompt(...)

    # New path
    new_result = await agent_app.ainvoke(initial_state, config=run_config)

    # Compare
    assert_ipc_messages_equivalent(old_result.ipc_log, new_result.ipc_log)
    assert_memory_state_equivalent(old_result.memory, new_result.memory)
    assert_audit_log_equivalent(old_result.audit, new_result.audit)
```

---

## Complete File Manifest

### New Files (14 files)

```
agent_host/adapters/langchain/__init__.py              # Package init
agent_host/adapters/langchain/tools.py                 # LangChainToolAdapter (sync)
agent_host/adapters/langchain/async_tools.py           # Async note/screen adapters
agent_host/adapters/langchain/tool_factory.py          # build_langchain_tools()
agent_host/adapters/langchain/llm.py                   # LangChainLLMAdapter
agent_host/adapters/langchain/message_utils.py         # Message format conversion
agent_host/adapters/langchain/checkpointer.py          # EncryptedCheckpointSaver
agent_host/adapters/langchain/streaming_bridge.py      # IPC streaming bridge
agent_host/core/graph/__init__.py                      # Package init
agent_host/core/graph/state.py                         # AgentState TypedDict
agent_host/core/graph/config.py                        # AgentConfigurable
agent_host/core/graph/agent_graph.py                   # StateGraph builder + nodes
agent_host/core/graph/confirmation.py                  # Destructive tool confirmation
tests/unit/test_langchain_*.py                         # 12 test files
```

### Modified Files (4 files)

```
agent_host/main.py                  # Add LangGraph bootstrap path + feature flag
agent_host/config.py                # Add use_langgraph flag + langchain config
agent_host/memory/migration.py      # Add checkpoints table migration
pyproject.toml                      # Add langchain dependencies
```

### Deprecated (not deleted) Files (2 files)

```
agent_host/core/orchestrator.py     # Keep behind feature flag, remove in Phase 9
agent_host/adapters/llm/gemini_adapter.py  # Keep for reference, remove in Phase 9
```

### Unchanged Files (~120 files)

All tool plugins, handlers, memory system, IPC layer, audit logger, event bus, contracts, types, services, use cases, SwiftUI frontend.

---

## Rollback Strategy

### Feature flag rollback (instant, zero-risk)

```bash
# In .env:
AI_AGENT_USE_LANGGRAPH=false   # Instantly reverts to PromptOrchestrator
```

The feature flag in `config.py` routes the `prompt` IPC handler to either the old `PromptOrchestrator` or the new LangGraph path. Both paths share the same:
- Tool plugins
- Memory manager
- Audit logger
- IPC server
- Event bus

No data migration is required. Checkpoints are in a separate table and don't affect existing data.

### Git-based rollback (full revert)

```bash
git revert --no-commit HEAD~N..HEAD   # Revert all migration commits
git commit -m "Revert LangGraph migration"
```

### Data rollback

The `checkpoints` table is additive — it doesn't modify existing tables. To clean up:

```sql
DROP TABLE IF EXISTS checkpoints;
```

---

## Risk Register

| Risk | Likelihood | Impact | Mitigation |
|------|-----------|--------|------------|
| LangChain breaking change in minor version | Medium | High | Pin exact versions in pyproject.toml; test before upgrading |
| Streaming latency regression (first token) | Medium | Medium | Benchmark before/after; keep old path as fallback |
| Pydantic v2 conflicts with existing schemas | Low | High | Test `_build_pydantic_model()` against all 11 tool schemas |
| Checkpoint encryption adds >50ms per step | Low | Low | Benchmark; disable checkpointing for Direct mode |
| astream_events format changes between versions | Medium | Medium | Pin langgraph version; abstract behind streaming_bridge |
| Double retry (LangChain + gemini_client) | Medium | Medium | Disable LangChain retries, keep only yours |
| AsyncNoteToolAdapter context injection fails | Medium | High | Extensive testing; fallback to direct plugin.execute() |
| Memory leak from LangChain object creation | Low | Medium | Profile with 100-turn conversations; compare to baseline |
| Thread safety with shared MemoryStore access | Low | High | Keep existing lock patterns; checkpointer uses own lock |
| graph.ainvoke() timeout differs from orchestrator | Medium | Medium | Match timeout config; wrap with asyncio.wait_for() |

---

## Implementation Order & Dependencies

```
Phase 1 (Tool Adapters)           ← No dependencies, start here
  |
Phase 2 (LLM Provider)            ← Independent of Phase 1
  |
Phase 3 (State Definition)        ← Independent, can parallel with 1+2
  |
Phase 4 (Checkpointer)            ← Needs Phase 3 for state schema
  |
Phase 5 (Agent Graph)             ← Needs Phases 1, 2, 3, 4
  |
Phase 6 (Streaming Bridge)        ← Needs Phase 5 for event types
  |
Phase 7 (Bootstrap Rewire)        ← Needs all above
  |
Phase 8 (Testing)                  ← Start unit tests in each phase;
                                     integration tests after Phase 7
```

**Phases 1, 2, 3 can run in parallel** — they have no interdependencies.

**Estimated effort per phase:**

| Phase | New Files | Modified Files | Complexity |
|-------|-----------|---------------|------------|
| 1. Tool Adapters | 4 | 0 | Low-Medium |
| 2. LLM Provider | 2 | 0 | Low |
| 3. State Definition | 2 | 0 | Low |
| 4. Checkpointer | 1 | 1 | Medium-High |
| 5. Agent Graph | 4 | 0 | **High** |
| 6. Streaming Bridge | 1 | 0 | Medium |
| 7. Bootstrap Rewire | 0 | 3 | Medium-High |
| 8. Testing | 12+ | 0 | High |

---

## Phase 9 (Future): Cleanup

After the feature flag has been running in production for 2+ weeks with no issues:

1. Remove `PromptOrchestrator` (`core/orchestrator.py`)
2. Remove `GeminiAdapter` (`adapters/llm/gemini_adapter.py`)
3. Remove the feature flag from `config.py` and `main.py`
4. Remove the `LLMProvider` protocol (replaced by LangChain's `BaseChatModel`)
5. Update `contracts/ports/` to remove `llm_provider.py`
6. Update all tests that reference the old orchestrator

---

## Appendix A: Version Pinning Strategy

```toml
# Pin EXACT minor versions to prevent surprise breakage:
langchain-core = "~0.3.28"            # Tilde = allow patch only
langchain-google-genai = "~2.1.4"
langgraph = "~0.4.8"
langgraph-checkpoint = "~2.0.12"
```

Review and bump monthly. Run full test suite before accepting any version bump.

## Appendix B: Environment Variable Additions

```bash
# .env additions:
AI_AGENT_USE_LANGGRAPH=false           # Feature flag (default: false = use old orchestrator)
AI_AGENT_LANGGRAPH_CHECKPOINT=true     # Enable/disable checkpointing (default: true)
AI_AGENT_LANGGRAPH_MAX_CONCURRENCY=1   # Max parallel tool calls (default: 1, sequential)
```
