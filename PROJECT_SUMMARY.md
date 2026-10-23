# macOS AI Automation Agent — Project Summary

## Objective

Build a production-grade, privacy-first AI assistant for macOS that transforms natural language into safe, auditable file management operations — replacing fragile shell scripts and manual Finder workflows with an intelligent agent that plans, explains, and executes multi-step file operations with user approval gates, semantic memory, and encrypted audit trails.

---

## Problem Statement

Power users and professionals accumulate thousands of files across nested directory structures. Organizing, searching, and batch-operating on these files involves repetitive manual effort in Finder or writing one-off shell scripts that are brittle, unauditable, and risk destructive mistakes (wrong `rm`, bad `mv` target). Existing AI assistants either lack filesystem access, run in the cloud (raising privacy concerns with personal file metadata), or execute operations without safeguards.

**This project solves three specific problems:**

1. **Tedious file organization** — Users describe intent in natural language ("organize my Downloads by file type into dated folders") and the agent generates, previews, and executes a structured plan with conflict resolution, rollback via trash-based deletion, and post-operation verification.

2. **Unsafe automation** — Most AI-to-filesystem integrations lack guardrails. This agent enforces path sandboxing, approval workflows for destructive operations, rate limiting, and tamper-evident audit logging with AES-256-GCM encryption — treating the AI as an untrusted principal operating within defined security boundaries.

3. **Context loss between sessions** — The agent maintains semantic memory (preferences, profile facts, task state) persisted in encrypted SQLite with embedding-based retrieval, so it remembers user preferences and past decisions across sessions without shipping data to the cloud.

---

## Tech Stack

| Layer | Technology | Purpose |
|-------|-----------|---------|
| **Backend** | Python 3.13+ / Poetry | Agent orchestration, tool execution, IPC server |
| **Frontend** | SwiftUI (macOS 14+ / iOS 17+) | Native floating panel UI with streaming responses |
| **LLM** | Google Gemini API (+ Vertex AI support) | Natural language understanding and tool-call generation |
| **IPC** | WebSocket (JSON-RPC 2.0) | Real-time bidirectional communication between Swift UI and Python backend |
| **Storage** | SQLite + AES-256-GCM | Encrypted session memory, semantic embeddings, plan state |
| **NLP** | Built-in classifier | Intent classification (clarification vs. new task detection) |
| **Security** | macOS Keychain, HMAC-SHA256, hash-chain audit logs | Key management, data integrity, tamper detection |
| **Testing** | pytest (53 test files, 17,500+ lines) | Unit, golden/snapshot, regression, and security hardening tests |

**Codebase:** ~34,400 lines of Python (backend) + ~28,300 lines of Swift (frontend) across 134 Python and 900+ Swift source files.

---

## Architecture Pattern: Hexagonal (Ports & Adapters)

### Why Hexagonal?

The core challenge of this system is that the **domain logic** (orchestrating prompts, managing sessions, executing tool chains) must integrate with many **volatile external systems** — a specific LLM API (Gemini today, potentially others tomorrow), a specific database (SQLite), a specific IPC transport (WebSocket), macOS Keychain, a built-in NLP classifier, and 12 distinct file/system operation tools. Each of these can change independently.

Hexagonal architecture was chosen because:

1. **Testability** — The core orchestrator and use cases depend only on Protocol interfaces (ports), not concrete implementations. Every external dependency can be substituted with a test double without monkeypatching imports. This enabled the 53-file test suite to cover security-critical paths (audit integrity, tool sandboxing, SSRF prevention) with deterministic tests.

2. **Security boundary enforcement** — The agent treats the LLM as an untrusted input source. By funneling all tool execution through port interfaces with schema validation, rate limiting, and path security checks at the adapter boundary, the architecture creates a natural choke point where security policies are enforced — regardless of what the LLM requests.

3. **Adapter swappability** — The `LLMProvider` port means switching from Gemini direct API to Vertex AI (or a future provider) requires only a new adapter, zero changes to orchestration logic. The same applies to storage (SQLite → PostgreSQL) or IPC (WebSocket → gRPC).

4. **Dependency direction discipline** — The strict ring structure (contracts → core → adapters → infrastructure) prevents the kind of circular imports and tangled dependencies that typically emerge in AI agent codebases where "everything calls everything."

---

## Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────────────┐
│                        SwiftUI Frontend (macOS/iOS)                     │
│                                                                         │
│  ┌──────────┐  ┌──────────┐  ┌────────────┐  ┌───────────────────────┐ │
│  │ Floating  │  │  Chat &  │  │  Settings  │  │  Permissions Manager  │ │
│  │  Panel    │  │ Streaming│  │   Views    │  │  (TCC, Accessibility) │ │
│  │ Window    │  │  State   │  │            │  │                       │ │
│  └────┬─────┘  └────┬─────┘  └────────────┘  └───────────────────────┘ │
│       │              │                                                   │
│       └──────┬───────┘                                                   │
│              │                                                           │
│       ┌──────▼──────┐                                                    │
│       │  IPC Client │ ← WebSocket + Streaming JSON Parser                │
│       └──────┬──────┘                                                    │
└──────────────┼──────────────────────────────────────────────────────────┘
               │
               │  WebSocket (JSON-RPC 2.0)
               │
┌──────────────┼──────────────────────────────────────────────────────────┐
│  Python      │  Backend                                                 │
│       ┌──────▼──────┐                                                    │
│       │  IPC Server │ ← Auth, rate limiting, message size limits         │
│       └──────┬──────┘                                                    │
│              │                                                           │
│  ════════════╪═══════════════════════════════════════════════════════     │
│  ║   Ring 0  │  CONTRACTS (Zero Dependencies)                     ║     │
│  ║           │                                                    ║     │
│  ║  ┌────────▼────────┐    ┌─────────────────────────────────┐    ║     │
│  ║  │  Domain Types   │    │        Port Interfaces          │    ║     │
│  ║  │                 │    │                                 │    ║     │
│  ║  │ • ExecutionMode │    │ • LLMProvider    • MemoryPort   │    ║     │
│  ║  │ • MemoryMode    │    │ • ToolPlugin     • EventBus     │    ║     │
│  ║  │ • SessionRecord │    │ • ModeHandler    • AuditPort    │    ║     │
│  ║  │ • MemoryRecord  │    │ • IPCPort        • PlanStore    │    ║     │
│  ║  │ • Result<T>     │    │ • NLPClassifier  • AsyncTool    │    ║     │
│  ║  │ • Event types   │    │                                 │    ║     │
│  ║  └─────────────────┘    └─────────────────────────────────┘    ║     │
│  ╚════════════════════════════════════════════════════════════════╝     │
│                                                                         │
│  ════════════════════════════════════════════════════════════════════     │
│  ║   Ring 1   CORE (Depends only on Contracts)                    ║     │
│  ║                                                                ║     │
│  ║  ┌─────────────────────────────────────────────────────────┐   ║     │
│  ║  │              Prompt Orchestrator                        │   ║     │
│  ║  │  Prompt → Mode Selection → LLM Call → Tool Parsing →   │   ║     │
│  ║  │  Schema Validation → Tool Execution → Continuation →   │   ║     │
│  ║  │  Memory Recording → Response Streaming                 │   ║     │
│  ║  └──────────┬──────────────────────┬──────────────────────┘   ║     │
│  ║             │                      │                          ║     │
│  ║  ┌──────────▼──────┐  ┌───────────▼──────────┐               ║     │
│  ║  │   Use Cases     │  │     Services         │               ║     │
│  ║  │                 │  │                       │               ║     │
│  ║  │ • ManageSession │  │ • PromptService       │               ║     │
│  ║  │ • ManageNotes   │  │ • RuntimeServices     │               ║     │
│  ║  │ • ManageMemory  │  │ • IPCBridge           │               ║     │
│  ║  │ • ManageModels  │  │                       │               ║     │
│  ║  └─────────────────┘  └───────────────────────┘               ║     │
│  ╚════════════════════════════════════════════════════════════════╝     │
│                                                                         │
│  ════════════════════════════════════════════════════════════════════     │
│  ║   Ring 2   ADAPTERS (Implement Ports, catch infra exceptions)  ║     │
│  ║                                                                ║     │
│  ║  ┌──────────────┐ ┌──────────────┐ ┌────────────────────────┐ ║     │
│  ║  │ Gemini LLM   │ │ Memory Store │ │     Event Bus          │ ║     │
│  ║  │ Adapter      │ │ Adapter      │ │ (In-Memory Pub/Sub)    │ ║     │
│  ║  └──────────────┘ └──────────────┘ └────────────────────────┘ ║     │
│  ║  ┌──────────────┐ ┌──────────────┐ ┌────────────────────────┐ ║     │
│  ║  │ WebSocket    │ │ Audit        │ │   NLP Classifier       │ ║     │
│  ║  │ IPC Adapter  │ │ Adapter      │ │   (Builtin NLP)        │ ║     │
│  ║  └──────────────┘ └──────────────┘ └────────────────────────┘ ║     │
│  ║                                                                ║     │
│  ║  ┌─────────── Mode Handlers ──────────┐                       ║     │
│  ║  │ Direct │ Plan (State Machine) │ Teacher │                  ║     │
│  ║  └────────────────────────────────────┘                       ║     │
│  ║                                                                ║     │
│  ║  ┌─────────── Tool Plugins ───────────────────────────────┐   ║     │
│  ║  │ files (find/read/info/propose/apply) │ shell           │   ║     │
│  ║  │ browse_web │ read_screen │ manage_notes                │   ║     │
│  ║  │ computer_use │ grant_folder_access │ request_perm.     │   ║     │
│  ║  └────────────────────────────────────────────────────────┘   ║     │
│  ╚════════════════════════════════════════════════════════════════╝     │
│                                                                         │
│  ┌─────────────────── Infrastructure ────────────────────────────────┐  │
│  │ SQLite + AES-256-GCM │ macOS Keychain │ Gemini SDK │ regex      │  │
│  │ HMAC Chain Audit Logs │ DNS-over-HTTPS │ Drawbridge │ websockets │  │
│  └───────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Execution Modes

The agent supports three distinct execution modes, selectable per-session from the UI:

### Direct Mode
Executes tool calls immediately as the LLM returns them. Suited for read-only queries ("find all PDFs in Documents modified this week") where an approval step would add unnecessary friction.

### Plan Mode
Implements a structured workflow for operations that modify the filesystem:
1. **Clarification** — NLP classifier detects whether the user's prompt has ambiguous requirements; if so, asks clarifying questions before planning.
2. **Discovery** — Read-only `files` find/read/info calls before the first propose (`AI_AGENT_PLAN_MODE_DISCOVERY_BEFORE_PLANNER`, default 20, clamped 0..20).
3. **Plan Generation** — `files` action=propose builds a reviewed operation plan with a conflict policy per op.
4. **User Approval** — `files` action=apply shows the exact plan on an approval card; nothing runs until the owner approves it (with Touch ID when it touches a protected path).
5. **Execution** — the change engine applies the approved plan with trash-based deletion, idempotency keys, run-time protected-path checks per op, and post-operation verification.

### Teacher Mode
Educational variant that captures explanatory notes about operations and decisions, designed for learning filesystem management patterns rather than just executing them.

---

## Security Architecture

Security is treated as a first-class architectural concern, not a bolt-on layer. The agent treats the LLM as an **untrusted input source** — its tool-call requests are validated, sandboxed, rate-limited, and audited before execution.

### Defense-in-Depth Layers

| Layer | Mechanism | Implementation |
|-------|-----------|----------------|
| **Path Sandboxing** | Configurable `allowed_roots` with symlink resolution and traversal prevention | `_path_security.py` |
| **Schema Validation** | All tool inputs validated against JSON Schema before execution | 14 schema files in `schemas/` |
| **Rate Limiting** | Per-tool sliding-window rate limits on the Tool Executor | `tools/executor.py` |
| **Approval Gates** | Plan Mode requires explicit user confirmation for destructive operations | `adapters/modes/plan/` |
| **SSRF Prevention** | URL validation, DNS-over-HTTPS, private IP blocking, redirect chain auditing, cloud metadata IP blocking | `browse_web/security.py`, `browse_web/dns.py` |
| **Encrypted Audit Trail** | Append-only JSONL logs with AES-256-GCM encryption, SHA-256 hash-chain integrity, automatic PII redaction | `audit_logger.py`, `redaction.py` |
| **Memory Guardrails** | Injection pattern detection, credential blocking, risk-tier classification for tool calls | `memory/guardrails.py` |
| **Key Management** | Master keys stored in macOS Keychain; session keys derived per-database | `memory/keychain.py`, `memory/crypto.py` |
| **Shell Sandbox** | Every command under `sandbox-exec` (writes only in allowed roots; `.git` internals, `.envrc`, home dotfiles and `~/Library` denied), approval cards, Touch ID for outside-root writes and sudo | `adapters/tools/shell/`, `ui/AIAgentUI/Services/Shell/` |
| **Files Protection** | Protected paths need Touch ID and are re-checked per op at run time; sensitive reads ask first; no symlink creation | `adapters/tools/files/` |
| **Secure Defaults** | Dangerous features disabled by default (`audit_include_prompt=false`, TLS verification enforced; opening apps/files is a carded shell `open`) | `config.py` |

---

## Semantic Memory System

The agent maintains persistent, encrypted semantic memory across sessions:

- **Memory Kinds**: Preferences, profile facts, task state, artifact references — extracted from conversations and stored with confidence scores and provenance tracking.
- **Retrieval**: Embedding-based semantic search (Gemini text-embedding-004) augments each prompt with relevant historical context via `MemoryContextBundle`.
- **Privacy Controls**: Per-session `MemoryMode` (on/off/ephemeral), encrypted SQLite storage, macOS Keychain-backed keys, configurable Vertex AI routing for enterprise compliance.
- **Guardrails**: Stored memories are validated against injection patterns and credential formats before persistence.

---

## IPC & Frontend Architecture

The SwiftUI frontend communicates with the Python backend over WebSocket using a JSON-RPC 2.0 protocol:

- **Backend Launcher** — The Swift app spawns and manages the Python backend process, detecting Tailscale endpoints for remote pairing.
- **Streaming Parser** — Incremental line-by-line JSON parser handles real-time streaming of LLM responses, tool call status updates, and system messages.
- **State Segregation** — `AppState` (session management), `ChatState` (high-frequency streaming), `ConnectionState` (backend status), and `UIThemeState` (presentation) are isolated observable singletons to minimize SwiftUI re-render scope.
- **Floating Panel** — macOS uses a custom `NSPanel` with edge snapping, global hotkeys (Cmd+K), and opacity controls; iOS uses standard `WindowGroup`.

---

## Testing Strategy

| Category | Coverage | Examples |
|----------|----------|---------|
| **Architecture Rules** | Import direction enforcement, ring isolation validation | `test_architecture_rules.py` |
| **Security Hardening** | SSRF prevention, DNS rebinding, path traversal, tool sandboxing | `test_browse_web_security.py` (~25K lines), `test_tool_executor_hardening_precision.py` (~50K lines) |
| **Audit Integrity** | Hash-chain verification, encryption round-trips, tamper detection | `test_audit_logger_integrity.py`, `test_audit_encryption.py` |
| **Config Security** | Secure-by-default validation, opt-in control enforcement | `test_config_security_defaults.py` |
| **IPC Protocol** | Framing validation, auth enforcement, buffer limits | `test_ipc_framing_hardening.py`, `test_ipc_rate_limiting.py` |
| **Files Protection** | Protected destinations, repo trees and per-entry run-time checks, cloud folders, sensitive reads, card sanitizer | `test_files_protected_destinations.py`, `test_files_repo_trees.py`, `test_files_cloud_folders.py`, `test_files_sensitive_read.py`, `test_files_card_sanitizer.py` |
| **Golden/Snapshot** | Regression detection for tool output formats | `tests/golden/` |

---

## Key Design Decisions

1. **WebSocket over Unix sockets for IPC** — Chose WebSocket over XPC or direct FFI because it enables the Python backend to run as an independent process with its own dependency tree (google-genai, cryptography) without embedding Python in the Swift process. Also enables remote pairing via Tailscale.

2. **Trash-based deletion over hard delete** — `files apply` moves files to system trash rather than permanent deletion, providing a safety net for AI-initiated operations that can't be undone at the protocol level.

3. **Plan Mode clarification-first** — Rather than generating plans from ambiguous prompts and hoping the user catches mistakes during review, the agent uses NLP classification to detect incomplete requirements and asks clarifying questions *before* planning. This reduces plan rejection rates and wasted LLM calls.

4. **Frozen dataclasses for domain types** — All domain value objects (`SessionRecord`, `MemoryRecord`, `MemoryHit`, etc.) are immutable `@dataclass(frozen=True)`, preventing accidental mutation as they cross architectural boundaries.

5. **Error boundary pattern in adapters** — Every adapter catches non-domain exceptions from infrastructure libraries and wraps them in `AdapterError`, ensuring the core never leaks raw `sqlite3`, `google.api_core`, or `websockets` exceptions.

---

## Metrics at a Glance

| Metric | Value |
|--------|-------|
| Python source lines (backend) | ~42,300 |
| Swift source lines (frontend, incl. tests) | ~68,700 |
| Test source lines (Python) | ~25,400 |
| Test files (Python) | 85 |
| Port interfaces | 11 |
| Tool plugins | 12 |
| JSON tool schemas | 14 (12 tool plugins + `grant_folder_access` and `request_permission`, which have no backend plugin) |
| Domain event types | 11 |
| Execution modes | 3 |
| Security audit findings remediated | 5/5 |
