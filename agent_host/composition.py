"""Composition-root builders for the tool plugins (used by main.py).

Extracted from main.py to keep the entry point compact; both builders fail
closed on any plugin init or health problem."""

from __future__ import annotations

import os
import time
import logging
from collections.abc import AsyncIterator, Callable
from contextlib import asynccontextmanager
from pathlib import Path
from typing import TYPE_CHECKING, Any

from agent_host.config import Config
from agent_host.tools.executor import ToolExecutor

if TYPE_CHECKING:
    from agent_host.contracts.ports.roots import BlockedSet
    from agent_host.contracts.ports.owner_auth import OwnerAuthVerifier

logger = logging.getLogger(__name__)


def build_owner_auth_verifier() -> OwnerAuthVerifier:
    from agent_host.adapters.ipc.owner_auth_asserted import AssertedOwnerAuth

    return AssertedOwnerAuth()


def build_blocked_paths(config: Config) -> BlockedSet:
    from agent_host.adapters.tools._path_security import account_homes, build_blocked_set, install_root

    roots = list(dict.fromkeys(r.expanduser().resolve(strict=False) for r in config.allowed_roots))
    root = install_root()
    blocked = build_blocked_set(home=Path.home(), extra_homes=account_homes(),
                                memory_root=config.memory_root, audit_log_path=config.audit_log_path,
                                allowed_roots=roots, install_root=root, env_files=(root / ".env",))
    for allowed in roots:
        if hit := blocked.match(str(allowed)):
            logger.error("Allowed root %s is in an always-blocked location (%s); "
                         "blocked portions remain inaccessible", allowed, hit.label)
    return blocked


def _build_strict_tool_executor(
    config: Config,
    event_bus: Any,
    *,
    circuit_breaker: Any | None = None,
    idempotency_store: Any | None = None,
    operation_journal: Any | None = None,
    blocked: BlockedSet | None = None,
) -> tuple[ToolExecutor, list[Path]]:
    """Build the required sync tool plugins and fail closed on any startup issue."""
    from agent_host.adapters.tools.browse_web import BrowseWebPlugin
    from agent_host.adapters.tools.computer_use.plugin import ComputerUsePlugin
    from agent_host.adapters.tools.files import FilesPlugin
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    blocked = blocked if blocked is not None else build_blocked_paths(config)
    roots_list = [
        root.expanduser().resolve(strict=False) for root in config.allowed_roots
    ]
    roots_list = list(dict.fromkeys(roots_list))

    plugin_specs: list[tuple[str, Any, dict[str, Any]]] = [
        ("files", FilesPlugin, {"allowed_roots": roots_list, "plan_store": InMemoryPlanStore(),
                                 "search_scan_limit": max(200, int(config.search_scan_limit)),
                                 "operation_journal": operation_journal, "blocked": blocked}),
        ("browse_web", BrowseWebPlugin, {}),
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
    from agent_host.adapters.tools.read_screen import ReadScreenPlugin
    from agent_host.adapters.tools.shell.plugin import ShellPlugin

    async_plugins: dict[str, Any] = {}
    # ShellPlugin is wired later by register_shell (it needs the server and the stores).
    for plugin_cls in (ManageNotesPlugin, ReadScreenPlugin, ShellPlugin):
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


def build_task_journal(*, config: Config, memory_manager: Any, ipc_bridge: Any,
                       audit_logger: Any, operation_journal: Any, clock: Any,
                       undo_reporting: bool = False) -> Any:
    """Phase 2 receipts (docs/backend-plan/03 §6.4): every prompt is a task whose receipt is
    host facts only, sealed with the receipts purpose key in the always-blocked state root.
    Without a purpose key the journal keeps receipts in memory only."""
    from agent_host.adapters.storage.receipt_store import SealedReceiptStore
    from agent_host.contracts.ports.receipt_retention import FixedReceiptRetention
    from agent_host.core.services.task_journal import TaskJournal

    store = None
    key_source = getattr(getattr(memory_manager, "store", None), "purpose_key", None)
    if callable(key_source):
        store = SealedReceiptStore(config.memory_root.parent / "receipts", key_source("receipts"))
    journal = TaskJournal(ipc_bridge=ipc_bridge, clock=clock, audit_logger=audit_logger,
                          store=store, retention=FixedReceiptRetention(),
                          oplog_position=operation_journal.position,
                          oplog_reader=operation_journal.read_from, undo_reporting=undo_reporting)
    return journal


def register_task_methods(*, server: Any, journal: Any, clock: Any,
                          undo: Any, audit_logger: Any) -> None:
    """Advertise only the receipt methods that have a backend on this Mac."""
    from agent_host.core.use_cases.manage_tasks import TaskUseCases

    use_cases = TaskUseCases(journal=journal, retention=journal.retention, clock=clock,
                             undo=undo, audit_logger=audit_logger,
                             owner_auth=build_owner_auth_verifier())
    advertise = getattr(server, "advertise_feature", None)
    for method, handler in use_cases.handlers().items():
        server.register_handler(method, handler)
        if callable(advertise):
            advertise(method)


def build_approval_wiring(
    ipc_bridge: Any, pending_tool_confirmations: dict, *, timeout_s: float,
    clock: Any = None, audit: Any = None, timeout_exempt: Any = None, audit_record: Any = None,
    outcome_sink: Any = None,
) -> tuple[Any, dict[str, tuple[str, bool]], Any]:
    """Owner approvals (T0): the port, its shared answer table and the per-action
    request_permission classifier. Tools register their classes on the classifier."""
    from agent_host.adapters.ipc_approval import IPCApprovalPort, PluginPermissionClassifier
    from agent_host.adapters.tools.files import FilesPlugin

    approval_responses: dict[str, tuple[str, bool]] = {}
    port = IPCApprovalPort(
        ipc_bridge, pending_tool_confirmations, approval_responses, timeout_s=timeout_s,
        clock=clock, audit=audit, audit_record=audit_record, outcome_sink=outcome_sink,
        **({"timeout_exempt": timeout_exempt} if timeout_exempt is not None else {}),
    )
    classifier = PluginPermissionClassifier()
    classifier.register("files", FilesPlugin.permission_class)
    return port, approval_responses, classifier


def register_shell(
    server: Any,
    config: Config,
    memory_manager: Any,
    audit_logger: Any,
    event_bus: Any,
    async_plugins: dict[str, Any],
    permission_classifier: Any,
    plan_mode_allowed_tools: set[str],
    disconnect_handler: Any,
    *,
    files_plugin: Any,
    developer_bin: Callable[[], str | None] | None = None,
    owner_path: str | None = None,
    computer_shell: Callable[[Any], None] | None = None,
    computer_access: Callable[[Any], None] | None = None,
    blocked: BlockedSet | None = None,
) -> Any:
    """Wire the ``shell`` tool (S4a, docs/shell-protocol.md) and return its IPC handlers.

    - configures the async plugin with the session client, the allow store (keyed by a
      purpose key derived from the memory master key), the allowed roots and the audit log;
    - computes the session base PATH once (Ruling 46);
    - registers the per-action request_permission classes and adds ``shell`` to Plan
      Mode's tools (the plugin itself allows only read-only commands there);
    - registers ``shell.output``/``done``/``stop``/``jobs`` and the Settings RPCs
      ``shell.allow_list``/``allow_remove``;
    - ends a chat's shell when the chat is deleted, and forgets a connection's shells
      when it disconnects (then runs ``disconnect_handler``);
    - hands computer use the same sandbox (allowed roots, home, base PATH), the shell's
      model-text redactor and its classifier for ``run_shell`` (S7, Ruling 75), through
      ``computer_shell``.
    """
    from agent_host.adapters.tools.shell.allow_store import ExactCommandAllowStore
    from agent_host.adapters.tools._path_security import install_root, install_write_paths
    from agent_host.adapters.tools.shell.computer_use import assess_for_computer_use
    from agent_host.adapters.tools.shell.ipc_handlers import ShellIPCHandlers
    from agent_host.adapters.tools.shell.program_paths import build_base_path, developer_bin_dir
    from agent_host.adapters.tools.shell.redact import redact
    from agent_host.adapters.tools.shell.session_client import ShellSessionClient
    from agent_host.contracts.types.computer_shell import ComputerShellContext

    plugin = async_plugins.get("shell")
    if plugin is None:
        raise RuntimeError("Required async plugin 'shell' is not registered")
    home = Path.home().resolve(strict=False)
    blocked = blocked if blocked is not None else build_blocked_paths(config)
    roots = list(dict.fromkeys(
        root.expanduser().resolve(strict=False) for root in config.allowed_roots
    ))
    base_path = build_base_path(
        os.environ.get("PATH", "") if owner_path is None else owner_path,
        developer_bin=(developer_bin or developer_bin_dir)(),
        roots=roots,
        home=home,
    )
    allow_store = None
    key_source = getattr(getattr(memory_manager, "store", None), "shell_allow_key", None)
    if callable(key_source):
        allow_store = ExactCommandAllowStore(
            config.memory_root.parent / "shell" / "allow.bin", key_source(), shared_roots=roots,
        )
    client = ShellSessionClient(
        home=str(home), base_path=base_path, allowed_roots=[str(root) for root in roots],
        hard_denied_writes=[str(path) for path in install_write_paths(install_root())],
    )

    def audit(event: str, data: dict[str, Any]) -> None:
        audit_logger.log_event(event, data)

    plugin.configure(client=client, allow_store=allow_store, allowed_roots=roots, home=home,
                     blocked=blocked,
                     audit=audit)
    # Agent environment (Phase E): the owner's access mode per workspace, set only from the
    # app (access.*), read by the shell through the AccessModes port.
    purpose_key = getattr(getattr(memory_manager, "store", None), "purpose_key", None)
    if callable(purpose_key):
        from agent_host.adapters.access.ipc import AccessIPCHandlers
        from agent_host.adapters.access.store import AccessStateStore

        access_store = AccessStateStore(config.memory_root.parent / "access" / "modes.bin",
                                        purpose_key("access"), shared_roots=roots)
        access = AccessIPCHandlers(access_store, build_owner_auth_verifier(), audit=audit,
                                   broadcast=getattr(server, "broadcast", None),
                                   granted_roots=lambda: roots, blocked=lambda: blocked)
        server.register_handler("access.get", access.handle_get)
        server.register_handler("access.list", access.handle_list)
        server.register_handler("access.set", access.handle_set)
        server.register_handler("access.add_folder", access.handle_add_folder)
        server.register_handler("access.remove_folder", access.handle_remove_folder)
        server.register_handler("access.set_folder", access.handle_set_folder)
        plugin.configure(access=access_store)
        if files_plugin is not None:
            files_plugin.access = access_store  # Read Only refuses every files change
        if computer_access is not None:
            computer_access(access_store)  # computer use follows the chat workspace's mode
    permission_classifier.register("shell", plugin.permission_class)
    plan_mode_allowed_tools.add("shell")

    handlers = ShellIPCHandlers(client, allow_store)
    server.register_handler("shell.output", handlers.handle_output)
    server.register_handler("shell.done", handlers.handle_done)
    async def handle_app_stop(request: Any, client: Any) -> None:
        plugin.revoke_bridge()  # Phase F: owner Stop ends every outstanding `mac` ticket
        await handlers.handle_app_stop(request, client)

    server.register_handler("shell.stop", handle_app_stop)
    server.register_handler("shell.jobs", handlers.handle_jobs)
    server.register_handler("shell.allow_list", handlers.handle_allow_list)
    server.register_handler("shell.allow_remove", handlers.handle_allow_remove)
    from agent_host.adapters.tools.shell.landing_ipc import LandingIPCHandlers

    landing = LandingIPCHandlers(plugin)  # VM edits: the owner's Undo and conflict answers
    server.register_handler("shell.landing_undo", landing.handle_undo)
    server.register_handler("shell.conflict_resolve", landing.handle_resolve)

    async def handle_bridge_redeem(request: Any, client: Any) -> None:
        import json

        from agent_host.contracts.types.ipc_messages import ResultMessage

        params = request.params if isinstance(getattr(request, "params", None), dict) else {}
        reply = await plugin.bridge.redeem(params)
        await client.send(ResultMessage.create(request.id, json.dumps(reply)).to_bytes())

    server.register_handler("bridge.redeem", handle_bridge_redeem)  # Phase F, app → backend
    plugin.bridge.protected_ports = lambda: tuple(  # `mac port` never reaches our own IPC
        port for port in (getattr(server, "port", None),) if isinstance(port, int))
    event_bus.subscribe("session.deleted", handlers.on_session_deleted)
    server.set_disconnect_handler(handlers.wrap_disconnect(disconnect_handler))
    if computer_shell is not None:
        def assess(command: str, cwd: str) -> Any:
            return assess_for_computer_use(command, cwd=cwd, allowed_roots=roots, home=home,
                                           base_path=base_path, blocked=blocked)

        computer_shell(ComputerShellContext(
            allowed_roots=tuple(client.allowed_roots), home=client.home,
            base_path=base_path, redact=redact, assess=assess,
            hard_denied_writes=client.hard_denied_writes,
        ))
    return handlers


def build_skill_service(config: Config, audit: Any, tool_executor: Any) -> Any:
    """Skills (Session 2): global skills in ``~/.aiagent/skills`` plus each granted folder's
    ``.aiagent/skills``, and the read-only ``skill`` tool. The owner's toggles and approvals
    live beside the audit log, in the always-blocked state folder the agent can't write."""
    from agent_host.adapters.skills.github import GitHubSkillFetcher
    from agent_host.adapters.skills.library import FileSkillLibrary
    from agent_host.adapters.skills.state_store import JsonSkillStateStore
    from agent_host.adapters.tools.skill import SkillPlugin
    from agent_host.core.skills.service import SkillService
    from agent_host.memory.clock import SystemClock

    library = FileSkillLibrary(Path.home() / ".aiagent" / "skills",
                               lambda: list(config.allowed_roots))
    store = JsonSkillStateStore(Path(config.audit_log_path).parent / "skills-state.json")
    service = SkillService(library, store, clock=SystemClock(),
                           audit=getattr(audit, "log_event", None),
                           fetcher=GitHubSkillFetcher(client_factory=github_import_client))
    tool_executor.register(SkillPlugin(service))
    return service


async def github_import_policy(url: str) -> None:
    """``SSRFProxy`` policy for skill imports: GitHub's API and raw-file hosts only."""
    from agent_host.adapters.skills.github import is_github_host
    from agent_host.adapters.tools.browse_web.security import URLSecurityViolation

    if not is_github_host(url):
        raise URLSecurityViolation("Only GitHub is allowed for skill imports")


@asynccontextmanager
async def github_import_client() -> AsyncIterator[Any]:
    """An HTTP client for skill imports behind the browse_web SSRF proxy (DNS over HTTPS,
    private and metadata addresses refused, byte/request/time budgets, GitHub only)."""
    import httpx

    from agent_host.adapters.tools.browse_web.ssrf_proxy import SSRFProxy

    async with SSRFProxy(policy_check=github_import_policy, max_bytes=4 * 1024 * 1024,
                         total_bytes=12 * 1024 * 1024, timeout=15) as proxy:
        async with httpx.AsyncClient(
            proxy=httpx.Proxy(proxy.url, auth=(proxy.username, proxy.password)),
            verify=True, trust_env=False, follow_redirects=False, timeout=10,
            limits=httpx.Limits(max_connections=4, max_keepalive_connections=4),
        ) as client:
            yield client


def build_background(config: Config, runs: Any, broadcast: Any, record_audit: Any, clock: Any,
                     spend_gate: Any = None) -> tuple[Any, Any]:
    """Background tasks and the Inbox (Session 2) over the run manager. The Inbox is kept
    beside the audit log, in the always-blocked state folder."""
    from agent_host.adapters.background.inbox_store import JsonInboxStore
    from agent_host.core.background.inbox import Inbox
    from agent_host.core.background.service import BackgroundService
    from agent_host.core.use_cases.manage_background import BackgroundUseCases

    async def record(event: str, data: dict[str, Any]) -> None:
        if record_audit is not None:  # ids and counts only: never task text
            await record_audit(event, {**data, "request_id": str(data.get("run_id", "inbox"))})

    store = JsonInboxStore(Path(config.audit_log_path).parent / "inbox.json")
    # Session 3's daily cap: a task stopped by a restart never resumes on its own at the cap.
    spend_allowed = (lambda: bool(spend_gate.check().allowed)) if spend_gate is not None else None
    service = BackgroundService(runs, Inbox(clock=clock), store, clock=clock, audit=record,
                                spend_allowed=spend_allowed)
    use_cases = BackgroundUseCases(service=service, broadcast=broadcast)
    service.set_publisher(use_cases.publish, running_changed=use_cases.publish_running)
    return service, use_cases


def register_skills_and_background(*, server: Any, skill_service: Any, run_manager: Any,
                                   orchestrator: Any, approval_port: Any, runtime: Any,
                                   ipc_bridge: Any, timeout_seconds: float, config: Config,
                                   record_audit: Any, clock: Any, spend_gate: Any = None) -> Any:
    """Session 2 (docs/skills-inbox-protocol.md): the SKILLS prompt block and skill.* handlers;
    background tasks over the run manager with their 24 h approval window (owner decision) on
    every approval wait; run.background and inbox.*. Returns the BackgroundService, which
    main starts with the server and stops at shutdown."""
    from agent_host.core.use_cases.manage_skills import SKILL_METHODS, SkillUseCases

    orchestrator.set_skill_prompt_source(skill_service)
    # Projects (Session 4): project.* (owner-only) and each project's instructions in the prompt.
    from agent_host.adapters.storage.project_store import FileProjectStore
    from agent_host.core.use_cases.manage_projects import PROJECT_METHODS, ProjectUseCases
    project_store = FileProjectStore(config.memory_root / "projects.json")
    orchestrator.set_project_store(project_store)
    projects = ProjectUseCases(store=project_store, run_blocking=runtime.run_blocking_with_timeout,
                               timeout_seconds=timeout_seconds, broadcast=ipc_bridge.broadcast_lifecycle)
    for method in PROJECT_METHODS:
        server.register_handler(method, getattr(projects, "handle_" + method.split(".", 1)[1]))
    skills = SkillUseCases(service=skill_service, run_blocking=runtime.run_blocking_with_timeout,
                           timeout_seconds=timeout_seconds,
                           broadcast=ipc_bridge.broadcast_lifecycle)
    for method in SKILL_METHODS:
        server.register_handler(method, getattr(skills, "handle_" + method.split(".", 1)[1]))
    background, inbox = build_background(config, run_manager, ipc_bridge.broadcast_lifecycle,
                                         record_audit, clock, spend_gate)
    approval_port.set_window_policy(background.approval_window_ms)
    orchestrator.set_approval_window(background.approval_window_ms)
    for method, handler in inbox.handlers().items():
        server.register_handler(method, handler)
    if callable(advertise := getattr(server, "advertise_feature", None)):
        for feature in ("system.skill_events", "system.inbox_events", "system.project_events"):
            advertise(feature)
    return background


# ---------------------------------------------------------------------------
# Session 6: the usage meter (docs/usage-protocol.md)
# ---------------------------------------------------------------------------


class UsageServices:
    """The usage ledger as a usage (and progress) observer, its ``usage.*`` handlers and its
    ``usage.changed`` broadcasts. ``start`` / ``stop`` install and remove the observers."""

    def __init__(self, ledger: Any) -> None:
        self.ledger = ledger

    async def start(self) -> None:
        from agent_host.contracts.types.usage import (
            add_attempt_observer, add_usage_observer, add_usage_progress_observer,
        )

        await self.ledger.start()
        add_usage_observer(self.ledger.record)
        add_usage_progress_observer(self.ledger.progress)
        add_attempt_observer(self.ledger.attempt)   # Session 7 (M1): possibly charged calls

    async def stop(self) -> None:
        from agent_host.contracts.types.usage import (
            remove_attempt_observer, remove_usage_observer, remove_usage_progress_observer,
        )

        remove_usage_progress_observer(self.ledger.progress)
        remove_usage_observer(self.ledger.record)
        remove_attempt_observer(self.ledger.attempt)
        await self.ledger.stop()


def build_session6(*, config: Any, server: Any, ipc_bridge: Any, clock: Any, gemini_client: Any,
                   memory_manager: Any) -> UsageServices:
    """Session 6 in one call from ``main``: the usage meter (``usage.*``, ``usage.changed``),
    ``model.warm`` and speculative recall (``prompt.prepare``). Returns the usage services
    (``start`` / ``stop``)."""
    usage = build_usage_meter(state_dir=config.memory_root.parent / "usage", clock=clock,
                              server=server, ipc_bridge=ipc_bridge)
    register_model_warm(server, gemini_client)
    register_speculative_recall(server, memory_manager)
    return usage


def register_model_warm(server: Any, gemini_client: Any) -> None:
    """``model.warm`` (Session 6, UI-only): the app asks for it when the owner starts typing, so
    the first prompt after a pause doesn't wait on a TCP + TLS handshake. Rate-limited by the
    client; costs no tokens; never fails the caller."""
    import asyncio
    import json

    from agent_host.contracts.types.ipc_messages import ResultMessage

    async def handle_model_warm(request: Any, client: Any) -> None:
        warm = getattr(gemini_client, "warm_connection", None)
        warmed = bool(await asyncio.to_thread(warm)) if callable(warm) else False
        await client.send(ResultMessage.create(request.id, json.dumps({"warmed": warmed})).to_bytes())

    server.register_handler("model.warm", handle_model_warm)
    if callable(advertise := getattr(server, "advertise_feature", None)):
        advertise("model.warm")


def register_speculative_recall(server: Any, memory_manager: Any) -> Any:
    """``prompt.prepare`` (Session 6, UI-only): a draft after the owner paused typing; its query
    embedding is computed so recall is ready at Send (``SpeculativeRecall``). The app sends it
    only while the owner's "Prepare answers while I type" setting is on."""
    import json

    from agent_host.contracts.types.ipc_errors import reason_error
    from agent_host.contracts.types.ipc_messages import ResultMessage
    from agent_host.core.services.speculative_recall import MAX_CHARS, SpeculativeRecall

    recall = SpeculativeRecall(lambda: getattr(memory_manager, "_embedding_service", None))
    set_recall = getattr(memory_manager, "set_speculative_recall", None)
    if callable(set_recall):
        set_recall(recall)

    async def handle_prompt_prepare(request: Any, client: Any) -> None:
        params = request.params if isinstance(request.params, dict) else {}
        text, session_id = params.get("text"), params.get("session_id", "")
        if not isinstance(text, str) or len(text) > MAX_CHARS or not isinstance(session_id, str):
            await client.send(reason_error(request.id, "invalid_params",
                                           "text must be a string of at most 8000 characters").to_bytes())
            return
        prepared = await recall.prepare(text, session_id[:128])
        await client.send(ResultMessage.create(request.id, json.dumps({"prepared": prepared})).to_bytes())

    server.register_handler("prompt.prepare", handle_prompt_prepare)
    if callable(advertise := getattr(server, "advertise_feature", None)):
        advertise("prompt.prepare")
    return recall


def build_usage_meter(*, state_dir: Path, clock: Any, server: Any, ipc_bridge: Any) -> UsageServices:
    """``<state>/usage/usage.json``; registers ``usage.summary`` / ``usage.chat``."""
    from agent_host.adapters.storage.usage_store import JsonUsageStore
    from agent_host.core.services.usage_ledger import UsageLedger
    from agent_host.core.use_cases.manage_usage import UsageUseCases

    async def publish(event: dict[str, Any]) -> None:
        await ipc_bridge.broadcast_lifecycle("usage", "changed", event)

    ledger = UsageLedger(JsonUsageStore(state_dir / "usage.json"), clock, publish=publish)
    for method, handler in UsageUseCases(ledger).handlers().items():
        server.register_handler(method, handler)
    if callable(advertise := getattr(server, "advertise_feature", None)):
        advertise("usage.live")
    return UsageServices(ledger)


# ---------------------------------------------------------------------------
# Session 3: daily spend cap, task-aware layouts, mission control, best-of-N
# ---------------------------------------------------------------------------


def expected_call_cost(model: str, contents: Any, config: Any) -> Any:
    """M9: what one model call is expected to cost (Decimal USD), from the one catalog: its text
    at about 4 characters per token at the model's input rate, plus its output limit (at most
    2,048 tokens when unset or larger) at the output rate. A model the catalog doesn't know uses
    the highest rates in force. An estimate for holding room under the daily limit, never a
    price: the ledger records the real cost."""
    from datetime import date
    from decimal import Decimal

    from agent_host.adapters.llm.budget_client import _text_of
    from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG

    text = _text_of(contents)
    if config is not None:
        text += _text_of(getattr(config, "system_instruction", None))
        text += _text_of(getattr(config, "tools", None))
    limit = getattr(config, "max_output_tokens", None) if config is not None else None
    output = min(limit, 2_048) if isinstance(limit, int) and limit > 0 else 2_048
    card, _ = DEFAULT_CATALOG.rate_for("gemini", model, on=date.today())
    if card is None:
        card = DEFAULT_CATALOG.fallback_rates("gemini", model, on=date.today())
    return (Decimal(len(text) // 4 + 1) * card.input_per_m
            + Decimal(output) * card.output_per_m) / Decimal(1_000_000)


def build_call_reserver(spend: Any) -> tuple[Any, Any]:
    """M9 (spec §18.10): the daily limit's reservation book over Session 3's spend ledger, and
    the reserver the Gemini client holds around every call. No limit, nothing reserved."""
    from agent_host.core.accounting.reservations import ReservationBook

    book = ReservationBook(limit_usd=lambda: spend.status().limit_usd,
                           spent_usd=lambda: spend.status().spent_usd,
                           day=lambda: spend.status().day)

    def reserver(model: str, contents: Any, config: Any) -> Any:
        return book.hold(expected_call_cost(model, contents, config))

    return reserver, book


def build_spend_ledger(state_dir: Path, clock: Any) -> Any:
    """The daily spend ledger (``<state>/mission/spend.json``). Built before the run manager,
    which asks it before every model call (``spend_gate``)."""
    from agent_host.adapters.storage.spend_store import JsonSpendStore
    from agent_host.core.mission.spend import SpendLedger

    return SpendLedger(JsonSpendStore(state_dir / "spend.json"), clock)


class MissionServices:
    """Session 3's services. ``start`` installs the usage observer and the model-call guard
    and starts one ``watch_all`` pump (facts → layouts → mission); ``stop`` undoes all of it."""

    def __init__(self, *, spend: Any, handlers: dict[str, Any], runs: Any = None,
                 layout_store: Any = None, layouts: Any = None, mission: Any = None,
                 facts: Any = None, best_of: Any = None, delegation: Any = None,
                 helper_caps: Any = None, archive: Any = None, history: Any = None) -> None:
        self.spend, self.handlers, self._runs = spend, handlers, runs
        self._layout_store, self.helper_caps = layout_store, helper_caps
        self.archive, self.history = archive, history
        self.layouts, self.mission, self.facts, self.best_of = layouts, mission, facts, best_of
        self.delegation = delegation
        self.reservations: Any = None        # Session 7 (M9): the daily limit's open holds
        self._pump: Any = None

    def register(self, server: Any) -> None:
        for name, handler in self.handlers.items():
            server.register_handler(name, handler)

    async def start(self) -> None:
        import asyncio

        from agent_host.contracts.types.usage import (
            add_usage_observer, install_model_call_guard,
        )

        await self.spend.start()
        add_usage_observer(self.spend.record)
        install_model_call_guard(self.spend.guard)
        # Session 7 (M9): concurrent calls hold their expected cost under the same limit.
        from agent_host.contracts.types.usage import install_model_call_reserver

        reserver, self.reservations = build_call_reserver(self.spend)
        install_model_call_reserver(reserver)
        if self.helper_caps is not None:
            await asyncio.to_thread(self.helper_caps.load)
        if self.archive is not None:
            await asyncio.to_thread(self.archive.load)
            if self.history is not None:
                await self.history.catch_up()   # runs Session 7 restored as stopped
        if self._layout_store is not None:
            await asyncio.to_thread(self._layout_store.load)
        if self._runs is not None:
            self._pump = asyncio.create_task(self._pump_events())

    async def _pump_events(self) -> None:
        async for event in self._runs.watch_all():
            # The history stage reads the facts' approval counts, so it runs after them.
            for stage in (self.facts.on_event, self.history.on_event, self.layouts.on_event,
                          self.mission.on_event):
                try:
                    result = stage(event)
                    if hasattr(result, "__await__"):
                        await result
                except Exception:
                    logger.exception("mission event stage failed")

    async def stop(self) -> None:
        import asyncio

        from agent_host.contracts.types.usage import (
            install_model_call_guard, remove_usage_observer,
        )

        if self._pump is not None:
            self._pump.cancel()
            await asyncio.gather(self._pump, return_exceptions=True)
            self._pump = None
        if self.history is not None:
            # Runs still going are indexed as stopped, so a restart doesn't lose them.
            await self.history.close_out()
        if self.delegation is not None:
            await self.delegation.close()
        if self.layouts is not None:
            await self.layouts.settle()
        if self.mission is not None:
            await self.mission.close()
        install_model_call_guard(None)
        from agent_host.contracts.types.usage import install_model_call_reserver

        install_model_call_reserver(None)
        remove_usage_observer(self.spend.record)
        await self.spend.stop()


def build_mission_control(*, spend: Any, state_dir: Path, server: Any, ipc_bridge: Any,
                          audit_logger: Any, gemini_client: Any, clock: Any, owner_auth: Any,
                          run_manager: Any = None, orchestrator: Any = None,
                          permission_classifier: Any = None,
                          memory_store: Any = None, plugins: Any = None) -> MissionServices:
    """Wire Session 3. Without a run manager only ``spend.*`` is registered; the cap still
    refuses prompts and stops model calls."""
    from agent_host.adapters.storage.helper_caps_store import JsonHelperCapsStore
    from agent_host.contracts.types.ipc_messages import SystemMessage
    from agent_host.core.mission.helper_caps import HelperCapsSettings
    from agent_host.core.use_cases.mission_handlers import MissionUseCases

    helper_caps = HelperCapsSettings(JsonHelperCapsStore(state_dir / "helper_caps.json"))
    if run_manager is None:
        uc = MissionUseCases(spend=spend, owner_auth=owner_auth, audit=audit_logger, clock=clock,
                             helper_caps=helper_caps)
        return MissionServices(spend=spend, handlers=uc.handlers(), helper_caps=helper_caps)

    from agent_host.adapters.llm.layout_hint import GeminiLayoutHint
    from agent_host.adapters.storage.layout_store import JsonLayoutStore
    from agent_host.adapters.storage.run_archive_store import JsonRunArchive
    from agent_host.adapters.storage.run_conversation import StoreRunConversation
    from agent_host.core.mission.facts import RunFactsBook
    from agent_host.core.mission.history import RunHistory
    from agent_host.core.mission.service import MissionControl
    from agent_host.core.orchestration.best_of_n import BestOfN
    from agent_host.core.orchestration.follow_up_lander import FollowUpLander
    from agent_host.core.workspace.service import LayoutService

    async def publish_layout(layout: Any) -> None:
        # Envelope id = run id, like the run manager's own run.* notifications.
        message = SystemMessage.lifecycle_event(
            layout.run_id, domain="run", action="layout", payload=layout.to_wire())
        enqueue = getattr(server, "enqueue_broadcast", None)
        if callable(enqueue):
            enqueue(message.to_bytes())
        else:
            await ipc_bridge.broadcast_system_message(message)

    layout_store = JsonLayoutStore(state_dir / "layouts.json")
    hint = GeminiLayoutHint(gemini_client) if gemini_client is not None else None
    facts = RunFactsBook()
    layouts = LayoutService(run_manager, layout_store, hint, publish_layout, clock=clock)
    async def bestof_discarded(group_id: str, workspace_ids: tuple[str, ...]) -> None:
        # Ids only: the app removes those copies (ClonedWorkspace) and the backend checks.
        await ipc_bridge.broadcast_lifecycle("mission", "bestof_discarded", {
            "group_id": group_id, "workspace_ids": list(workspace_ids)})

    shell_found = _ShellPluginRef(plugins)
    best_of = BestOfN(run_manager, spend, FollowUpLander(run_manager), facts, clock,
                      held=_LazyHeldEdits(shell_found), access=_LazyAccess(shell_found),
                      on_discarded=bestof_discarded)
    mission = MissionControl(run_manager, spend, clock, broadcast=ipc_bridge.broadcast_lifecycle,
                             layouts=layouts, groups=best_of)
    spend.on_change(mission.on_spend)
    # Reports and comparisons outlive the run manager's memory (mission/runs.json, no text).
    archive = JsonRunArchive(state_dir / "runs.json")
    history = RunHistory(run_manager, facts, archive, StoreRunConversation(memory_store)
                         if memory_store is not None else _NoConversation())
    delegation = _wire_delegation(run_manager, spend=spend, clock=clock,
                                  audit_logger=audit_logger, orchestrator=orchestrator,
                                  permission_classifier=permission_classifier,
                                  helper_caps=helper_caps)
    agent_mail = _wire_agent_mail(delegation, clock=clock, audit_logger=audit_logger,
                                  orchestrator=orchestrator, ipc_bridge=ipc_bridge,
                                  permission_classifier=permission_classifier)
    uc = MissionUseCases(spend=spend, owner_auth=owner_auth, audit=audit_logger, clock=clock,
                         runs=run_manager, layouts=layouts, mission=mission, facts=facts,
                         best_of=best_of, helper_caps=helper_caps, history=history,
                         delegation=delegation, agent_mail=agent_mail)
    return MissionServices(spend=spend, handlers=uc.handlers(), runs=run_manager,
                           layout_store=layout_store, layouts=layouts, mission=mission,
                           facts=facts, best_of=best_of, delegation=delegation,
                           helper_caps=helper_caps, archive=archive, history=history)


def _wire_agent_mail(delegation: Any, *, clock: Any, audit_logger: Any, orchestrator: Any,
                     ipc_bridge: Any, permission_classifier: Any) -> Any:
    """A team's messages (Session 3): the model tools, the step-boundary notice and the app's
    hint (``mission.agent_message``: ids only; the owner reads the text by RPC)."""
    import asyncio

    from agent_host.contracts.types.approval import PermissionClass
    from agent_host.core.orchestration.agent_mail import MAIL_TOOLS, AgentMail

    hints: set[asyncio.Task[Any]] = set()

    def notify(hint: dict[str, Any]) -> None:
        try:
            task = asyncio.get_running_loop().create_task(
                ipc_bridge.broadcast_lifecycle("mission", "agent_message", hint))
        except RuntimeError:
            return
        hints.add(task)
        task.add_done_callback(hints.discard)

    mail = AgentMail(delegation, clock=clock,
                     audit=lambda event, data: audit_logger.log_event(event, data),
                     notify=notify)
    if orchestrator is not None:
        orchestrator.set_agent_mail(mail)
    if permission_classifier is not None:
        for name in sorted(MAIL_TOOLS):
            permission_classifier.register(name, lambda _request, name=name: PermissionClass(
                required=False, note=f"{name} reaches only the agents on this task and needs "
                                     f"no permission. Call {name} now."))
    return mail


class _ShellPluginRef:
    """The shell plugin, found when first needed: main registers it after Session 3."""

    def __init__(self, plugins: Any) -> None:
        self._plugins = plugins

    def get(self, name: str = "shell") -> Any:
        return None if self._plugins is None else self._plugins.get(name)


class _LazyHeldEdits:
    """``HeldEditsPort`` over the shell plugin's clone-and-land, once it is registered."""

    def __init__(self, shell: _ShellPluginRef) -> None:
        self._shell = shell

    def _port(self) -> Any:
        from agent_host.adapters.tools.shell.held_edits import ShellHeldEdits
        from agent_host.contracts.types.errors import AdapterError

        plugin = self._shell.get()
        if plugin is None or not callable(getattr(plugin, "_registry", None)):
            raise AdapterError("the agent's environment isn't available", source="held_edits")
        return ShellHeldEdits(plugin)

    def available(self) -> bool:
        plugin = self._shell.get()
        if plugin is None or not callable(getattr(plugin, "_registry", None)):
            return False
        from agent_host.adapters.tools.shell.plugin import _vm_edit_enabled
        return _vm_edit_enabled()

    def diff(self, workspace_id: str) -> Any:
        return self._port().diff(workspace_id)

    async def release(self, workspace_id: str, **kwargs: Any) -> Any:
        return await self._port().release(workspace_id, **kwargs)

    def discard(self, workspace_id: str) -> tuple[str, ...]:
        return self._port().discard(workspace_id) if self.available() else ()

    def remaining(self, clones: tuple[str, ...]) -> tuple[str, ...]:
        return self._port().remaining(clones) if self.available() else ()


class _LazyAccess:
    """The owner's access modes (``access.*``), the store the files plugin enforces."""

    def __init__(self, plugins: _ShellPluginRef) -> None:
        self._plugins = plugins

    def mode_for(self, workspace_id: str) -> Any:
        access = getattr(self._plugins.get("files"), "access", None)
        return None if access is None else access.mode_for(workspace_id)

    def folders_for(self, workspace_id: str) -> list[Any]:
        access = getattr(self._plugins.get("files"), "access", None)
        return [] if access is None else access.folders_for(workspace_id)


class _NoConversation:
    """Without the memory store a report after a restart keeps the run's numbers only."""

    def read(self, session_id: str, run_id: Any) -> None:
        return None


def _wire_delegation(run_manager: Any, *, spend: Any, clock: Any, audit_logger: Any,
                     orchestrator: Any, permission_classifier: Any, helper_caps: Any) -> Any:
    """Lead + workers: the chat agent's ``delegate``/``collect`` tools (Session 3)."""
    from agent_host.contracts.types.approval import PermissionClass
    from agent_host.contracts.types.runs import run_id_of
    from agent_host.core.orchestration.delegation import DelegationService

    def audit(event: str, data: dict[str, Any]) -> None:
        audit_logger.log_event(event, data)

    delegation = DelegationService(run_manager, run_id_of=run_id_of, spend=spend, clock=clock,
                                   audit=audit, caps=helper_caps.get)
    if orchestrator is not None:
        orchestrator.set_delegation(delegation)
    if permission_classifier is not None:
        # Starting an agent changes nothing itself; each agent asks before its own changes.
        permission_classifier.register("delegate", lambda _request: PermissionClass(
            required=False, note="Starting an agent needs no permission: each agent asks "
                                 "before its own changes. Call delegate now."))
        # Reading or stopping only the caller's own agents changes nothing outside them.
        for name in ("agent_status", "stop_agent"):
            permission_classifier.register(name, lambda _request, name=name: PermissionClass(
                required=False, note=f"{name} reaches only the agents you started and needs "
                                     f"no permission. Call {name} now."))
    return delegation


def build_agent_runs(*, config: Config, infra: Any, orchestrator: Any, memory_manager: Any,
                     tool_executor: Any, active_prompt_tasks: dict[str, Any], runtime: Any,
                     record_audit: Any, clock: Any, spend_gate: Any,
                     tool_timeout_seconds: float, ipc_bridge: Any,
                     shell_plugin: Any = None) -> tuple[Any, Any, Any]:
    """Agent runs (docs/runs-protocol.md): the RunManager, its run.* handlers and the
    disconnect handler that ends both prompts and runs. Also the shared blackboard tool."""
    import asyncio

    from agent_host.adapters.storage.blackboard_store import FileBlackboardStore
    from agent_host.adapters.tools.blackboard import BlackboardPlugin
    from agent_host.contracts.types.runs import run_id_of
    from agent_host.core.runs.prompt_executor import PromptRunExecutor
    from agent_host.core.runs.run_manager import RunManager
    from agent_host.core.tool_scheduler import ConcurrencyGovernor
    from agent_host.core.use_cases.manage_runs import RunUseCases

    async def record_run_audit(event: str, data: dict[str, Any]) -> None:
        # Owner text never reaches the audit log: run events carry hashes only.
        await record_audit(event, {**data, "request_id": str(data["run_id"])})

    async def undo_run_file(token: str) -> bool:
        # Rewind: the files tool's own undo (owner-initiated, like a receipt's Undo).
        result = await runtime.run_blocking_with_timeout(
            label="tool.execute", timeout_seconds=tool_timeout_seconds,
            func=tool_executor.execute, args=("files", {"action": "undo", "undo_token": token}),
            request_id="run.rewind", method="run.rewind",
        )
        return isinstance(result, dict) and result.get("ok") is True

    files_plugin = tool_executor.get("files")

    async def undo_run_since(since_ms: int, tokens: list[str], plans: list[str],
                             prompt_ids: frozenset[str]) -> list[Any]:
        # Rewind: the run's direct changes, approved plans and VM landings since the
        # checkpoint, undone newest first (owner-initiated; each re-checked, protected places
        # still need their own card).
        from agent_host.adapters.tools.shell.landing_rewind import landing_undos

        changes = getattr(files_plugin, "changes", None)
        if changes is None:
            return []
        landing_undo = getattr(shell_plugin, "landing_undo", None)
        landings = landing_undos(landing_undo() if callable(landing_undo) else None,
                                 request_ids=prompt_ids, since_ms=since_ms)
        return list(await runtime.run_blocking_with_timeout(
            label="files.undo_since", timeout_seconds=tool_timeout_seconds, func=changes.undo_since,
            kwargs={"since_ms": since_ms, "tokens": tokens, "proposed_plans": plans,
                    "request_ids": prompt_ids, "now_ms": int(time.time() * 1000),
                    "external": landings},
            request_id="run.rewind", method="run.rewind",
        ))

    # Session 6: the owner's parallel chats and the runs share one governor. Runs count the
    # owner's working chats as load; a chat finishing admits the next queued run.
    chat_admission = infra.chat_admission
    run_manager = RunManager(
        executor=PromptRunExecutor(
            handle_prompt=infra.handle_prompt, handle_cancel=infra.handle_cancel,
            memory=memory_manager, active_tasks=active_prompt_tasks),
        governor=ConcurrencyGovernor(), clock=clock, audit=record_run_audit,
        computer_steer=infra.steer_live_computer, undo_file=undo_run_file,
        undo_since=undo_run_since,
        spend_gate=spend_gate,  # Session 3's daily cap parks working runs
        external_load=chat_admission.load,
    )
    chat_admission.bind(run_manager.governor, on_release=run_manager.capacity_changed)
    orchestrator.set_run_hooks(run_manager.hooks_for)

    def blackboard_run(request_id: str) -> tuple[str, str] | None:
        if (run_id := run_id_of(request_id)) is None:
            return None
        try:
            spec = run_manager.get(run_id).spec
        except LookupError:
            return None
        return spec.workspace_id, spec.task

    # One notes page per workspace, inside the memory root (always blocked to `files`).
    tool_executor.register(BlackboardPlugin(
        store=FileBlackboardStore(config.memory_root / "blackboard"), run_for=blackboard_run))
    # Projects (Session 4): past chats in the caller's own scope only (its run's workspace,
    # else its chat's signed project, else general).
    from agent_host.adapters.tools.past_chats.plugin import PastChatsPlugin
    def past_chats_run(request_id: str) -> tuple[str, str | None] | None:
        if (run_id := run_id_of(request_id)) is None:
            return None
        try:
            spec = run_manager.get(run_id).spec
        except LookupError:
            return None
        return spec.workspace_id, spec.lead_session

    tool_executor.register(PastChatsPlugin(memory=memory_manager, run_for=past_chats_run,
                                           session_for=ipc_bridge.session_for_request))

    async def session_exists(session_id: str) -> bool:
        return await asyncio.to_thread(memory_manager.get_session, session_id) is not None

    # Chat prompts: the same steering at step boundaries (prompt.steer, BACKEND.md R7).
    from agent_host.core.runs.chat_steering import ChatSteering

    async def send_steer_status(client: Any, request_id: str, payload: bytes) -> bool:
        return bool(await ipc_bridge.send_request_message(
            client=client, request_id=request_id, payload=payload, require_in_flight=False))

    chat_steering = ChatSteering(clock=clock, send=send_steer_status, audit=record_audit)
    orchestrator.set_chat_steering(chat_steering)
    run_uc = RunUseCases(runs=run_manager, session_exists=session_exists,
                         chat_steering=chat_steering)

    async def handle_client_disconnect(client: Any) -> None:
        await infra.handle_client_disconnect(client)
        await run_uc.client_disconnected(client)

    return run_manager, run_uc, handle_client_disconnect


# ---------------------------------------------------------------------------
# Session 7: memory and execution architecture (docs/memory-architecture/)
# ---------------------------------------------------------------------------


class MemoryArchServices:
    """Per-prompt services the orchestrator asks for: the selected model's context limit
    (capability registry + the cached model catalog, never a fetch) and the L1 manifest log."""

    def __init__(self, *, store: Any, gemini_client: Any) -> None:
        from agent_host.core.knowledge.manifests import ManifestLog

        self.store = store
        self._gemini = gemini_client
        self.manifests = ManifestLog(store, store) if store is not None else None
        self.flags: Any = None
        self.semantic: Any = None
        self.artifacts: Any = None
        self.durable: Any = None
        self.durable_pump: Any = None
        self.compactor: Any = None
        self.persist_allowed: Any = None
        self.forced: set[str] = set()                # request or run ids: compact next step
        self.skips: dict[str, str] = {}              # why an asked-for compaction stored nothing
        self.runs: Any = None
        self.usage_journal: Any = None
        self.knowledge: Any = None
        self.migration: Any = None           # the background L3 adoption of existing memories
        self.reembed: Any = None             # ADR-0006: the background re-embedding pass
        self.maintenance: Any = None         # arch.db retention sweeps (start, then every 6 h)
        self.cache_ratio: dict[str, float] = {}      # measured cached share per model
        self.finished_steps: list[int] = []          # model calls of finished runs (forecast)

    async def stop(self) -> None:
        """Backend shutdown: end the durable-runs flush loop, then write what it still held
        (a checkpoint queued in the last second must not wait for a flush that never comes)."""
        import asyncio

        pump, self.durable_pump = self.durable_pump, None
        if pump is not None:
            pump.cancel()
            await asyncio.gather(pump, return_exceptions=True)
        migration, self.migration = self.migration, None
        if migration is not None:              # resumable: whatever is left runs next start
            migration.cancel()
            await asyncio.gather(migration, return_exceptions=True)
        reembed, self.reembed = self.reembed, None
        if reembed is not None:                # resumable too: stale rows stay stale until done
            reembed.cancel()
            await asyncio.gather(reembed, return_exceptions=True)
        maintenance, self.maintenance = self.maintenance, None
        if maintenance is not None:
            maintenance.cancel()
            await asyncio.gather(maintenance, return_exceptions=True)
        if self.durable is not None:
            try:
                await self.durable.flush()
            except Exception:
                logger.warning("durable runs not flushed at shutdown", exc_info=True)

    def input_limit(self, model: str | None) -> int | None:
        from agent_host.adapters.llm.gemini_capabilities import capabilities_for, with_catalog

        name = (model or getattr(self._gemini, "model_name", "") or "").strip()
        if not name:
            return None
        catalog = getattr(self._gemini, "_cached_models", None) or []
        return with_catalog(capabilities_for("gemini", name), catalog, name).context_input_limit

    def record_manifest(self, request_id: str, session_id: str, manifest: Any) -> None:
        if self.manifests is not None:
            self.manifests.record(request_id, session_id, manifest)

    # -- adaptive compaction (spec §10; ADR-0005) ------------------------------------------

    def observe_usage(self, call: Any) -> None:
        """Usage observer: the measured share of prompt tokens served from the cache, per
        model (exponentially weighted). Memory only; never raises."""
        try:
            prompt = getattr(call, "prompt_tokens", None)
            cached = getattr(call, "cached_tokens", None)
            if not prompt or cached is None:
                return
            ratio = max(0.0, min(1.0, cached / prompt))
            known = self.cache_ratio.get(call.model)
            self.cache_ratio[call.model] = ratio if known is None else 0.8 * known + 0.2 * ratio
        except Exception:
            return

    def request_compaction(self, target: str) -> bool:
        """Compact Now (owner): the running prompt or run ``target`` compacts at its next step,
        whatever the economics say (protected content and validation still apply). A run is
        resolved to its current prompt's request id, so a resumed run never inherits an old
        press; False when that run isn't working."""
        from agent_host.contracts.types.runs import run_id_of

        run_id = run_id_of(target)
        if run_id is not None:
            current = getattr(self.runs, "current_prompt_id", None)
            live = current(run_id) if callable(current) else None
            if live is None:
                return False
            target = live
        self.forced.add(target)
        return True

    def _take_forced(self, request_id: str) -> bool:
        hit = request_id in self.forced
        self.forced.discard(request_id)
        return hit

    # What a run's card says when the owner asked and nothing was stored (the app has the
    # same words for the chat, keyed by reason).
    SKIP_NOTES: dict[str, str] = {
        "nothing_finished": "Nothing to compact yet: this task has no finished results to store.",
        "kept_original": "Kept everything: the compacted version couldn't be checked, so "
                         "nothing was stored.",
        "temporary_chat": "Nothing compacted: this is a temporary chat, so nothing is stored.",
        "turned_off": "Nothing compacted: compaction is turned off.",
    }

    def forced_skip(self, request_id: str) -> str | None:
        """Why Compact Now stored nothing for ``request_id`` (said once), or None."""
        return self.skips.pop(request_id, None)

    def note_skip(self, request_id: str, reason: str) -> dict[str, Any]:
        """The chat event's payload (a reason code only) and a plain status for a run."""
        from agent_host.contracts.types.runs import run_id_of

        run_id = run_id_of(request_id)
        note = getattr(self.runs, "note_status", None)
        if run_id is not None and callable(note) and reason in self.SKIP_NOTES:
            note(run_id, self.SKIP_NOTES[reason])
        return {"reason": reason, "forced": True}

    def note_compaction(self, request_id: str, decision: Any) -> dict[str, Any]:
        """What the timeline shows (counts and ids only), and a plain status for a run."""
        from agent_host.contracts.types.runs import run_id_of

        payload = {"archived": len(decision.archived),
                   "ids": [ref.evidence_id for ref in decision.archived][:20],
                   "tokens_before": decision.tokens_before,
                   "tokens_after": decision.tokens_after,
                   "forced": decision.trigger is not None and decision.trigger.value == "recovery",
                   "readable": True}
        run_id = run_id_of(request_id)
        note = getattr(self.runs, "note_status", None)
        if run_id is not None and callable(note):
            count = payload["archived"]
            note(run_id, f"Stored {count} finished result{'s' if count != 1 else ''} to keep "
                         "this task light; the agent can read them back.")
        return payload

    async def compact(self, request_id: str, history: list[Any], model: str | None, *,
                      revision: Any = lambda: 0, max_steps: int = 30
                      ) -> tuple[list[Any], Any] | None:
        """``(compacted history, decision)`` to use from the next call, or None to keep this
        one."""
        import asyncio
        from datetime import date

        from agent_host.adapters.llm.gemini_capabilities import capabilities_for
        from agent_host.contracts.types.memory_arch import RunIdentity
        from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
        from agent_host.contracts.types.memory_arch import CompactionTrigger
        from agent_host.core.context.compaction import (
            CompactionRequest, Economics, remaining_calls_forecast,
        )

        from agent_host.contracts.types.accounting import current_prompt_identity
        from agent_host.contracts.types.memory_arch import CompactionOutcome

        # Compact Now is used up here, whatever happens, so it never fires later by surprise;
        # when the owner asked and nothing is stored, the reason is kept for the timeline.
        forced = self._take_forced(request_id)

        def skipped(reason: str) -> tuple[list[Any], Any] | None:
            if forced:
                self.skips[request_id] = reason
            return None

        flags = self.flags
        if self.compactor is None or flags is None or not flags.enabled("adaptive_compaction"):
            return skipped("turned_off")
        identity = current_prompt_identity()
        if identity is not None and identity.memory_mode != "on":
            return skipped("temporary_chat")   # nothing archived to disk for such a chat
        persist = getattr(self, "persist_allowed", None)
        if callable(persist) and not await asyncio.to_thread(persist):
            return skipped("temporary_chat")   # the chat's stored mode is stricter
        name = (model or getattr(self._gemini, "model_name", "") or "").strip()
        if not name:
            return None
        card, _ = DEFAULT_CATALOG.rate_for("gemini", name, on=date.today())
        if card is None:
            card = DEFAULT_CATALOG.fallback_rates("gemini", name, on=date.today())
        steps = sum(1 for content in history if getattr(content, "role", "") == "model")
        remaining, why = remaining_calls_forecast(steps_so_far=steps,
                                                  finished_run_steps=self.finished_steps,
                                                  max_steps=max_steps)
        ratio = self.cache_ratio.get(name, 0.0)
        safe_id = "".join(ch if ch.isalnum() or ch in "._:-" else "-" for ch in request_id)[:128]
        request = CompactionRequest(
            identity=RunIdentity("owner", "general", safe_id or "request", state_version=steps),
            snapshot_event_seq=len(history), history=list(history),
            capabilities=capabilities_for("gemini", name),
            economics=Economics(input_rate=card.input_per_m,
                                cached_rate=card.cached_input_per_m or card.input_per_m,
                                cache_hit_ratio=ratio, remaining_calls=remaining,
                                assumptions=(f"forecast: {why}",)),
            input_limit_tokens=self.input_limit(name), reserve_tokens=8_000,
            trigger_hint=CompactionTrigger.RECOVERY if forced else None,
            current_revision=revision, current_length=lambda: len(history))
        try:
            result = await asyncio.to_thread(self.compactor.compact_context, request)
        except Exception as exc:
            flags.trip("adaptive_compaction", f"{type(exc).__name__} while compacting")
            return skipped("kept_original")
        if self.store is not None:
            try:
                import time as _time
                await asyncio.to_thread(self.store.log_compaction, safe_id or "request",
                                        result.decision, _time.time_ns() // 1_000_000)
            except Exception:
                logger.warning("compaction decision not logged", exc_info=True)
        raced = result.decision.committed and len(history) != request.snapshot_event_seq
        if raced or (not result.decision.committed
                     and result.decision.outcome is CompactionOutcome.DEFER):
            if forced:
                self.forced.add(request_id)    # a race or a pending call: the next step tries
            return None
        if not result.decision.committed:
            return skipped("nothing_finished"
                           if result.decision.outcome is CompactionOutcome.KEEP
                           else "kept_original")
        return result.history, result.decision


def govern_recall(memory: Any, knowledge: Any) -> None:
    """M3 (ADR-0012): L3 governs the existing long-term memory. Recall leaves out what the owner
    forgot or superseded (or a revoked scope), from the next prompt on (cached per scope until a
    knowledge write); each new memory is adopted with its provenance; a chat moved into or out of
    a project takes what it taught along (Session 4's move listener)."""
    import threading

    cache: dict[str, tuple[int, frozenset[str]]] = {}
    lock = threading.Lock()

    def excluded(scope: str, _session_id: str) -> frozenset[str]:
        revision = knowledge.revision
        with lock:
            hit = cache.get(scope)
            if hit is not None and hit[0] == revision:
                return hit[1]
        ids = knowledge.inactive_legacy_ids(scope=scope)
        with lock:
            cache[scope] = (revision, ids)
        return ids

    def adopt(session_id: str, records: list[Any]) -> None:
        scope = memory.scope_of_session(session_id).wire
        for record in records:
            _adopt_one(knowledge, record, scope)

    from agent_host.contracts.types.memory_arch import RecordKind
    from agent_host.core.context.retrieval import RetrievalService

    records: dict[tuple[str, str], tuple[int, list[Any]]] = {}
    kinds = (RecordKind.OWNER_PREFERENCE, RecordKind.PROJECT_FACT, RecordKind.PROJECT_DECISION)

    def active(scope: str, session_id: str) -> list[Any]:
        revision = knowledge.revision
        with lock:
            hit = records.get((scope, session_id))
            if hit is not None and hit[0] == revision:
                return hit[1]
        found = knowledge.active_for(scope=scope, session_id=session_id, kinds=kinds)
        with lock:
            records[(scope, session_id)] = (revision, found)
            while len(records) > 256:
                records.pop(next(iter(records)))
        return found

    def owner_knowledge(scope: str, session_id: str, prompt: str) -> list[tuple[str, str, str]]:
        found = active(scope, session_id)
        items = [(r.record_id, "owner_preference", text) for r, text in found
                 if r.kind == RecordKind.OWNER_PREFERENCE][:30]
        facts = RetrievalService(knowledge=lambda **_kw: [
            (r, text) for r, text in found if r.kind != RecordKind.OWNER_PREFERENCE])
        result = facts.retrieve(query=prompt, scope=scope, session_id=session_id,
                                budget_tokens=1_000)
        items += [(item.record_id, "owner_fact", item.text) for item in result.items]
        return items

    memory.set_recall_governor(excluded)
    memory.set_memory_saved_listener(adopt)
    memory.set_session_move_listener(knowledge.on_session_moved)
    memory.set_knowledge_source(owner_knowledge)


def _adopt_one(knowledge: Any, record: Any, scope: str) -> bool:
    if knowledge.is_adopted(record.memory_id, scope=scope):
        return False
    knowledge.adopt_legacy(
        memory_id=record.memory_id, scope=scope,
        legacy_kind=str(getattr(record.kind, "value", record.kind)),
        session_id=record.session_id, message_id=record.source_message_id,
        trust_flags=record.trust_flags, created_ms=int(record.created_at * 1000),
        fact_key=record.fact_key)
    return True


def adopt_legacy_memories(memory: Any, knowledge: Any) -> int:
    """The M3 migration: a governance sidecar for every existing memory, with exactly its
    recorded provenance. Idempotent and resumable (each one is checked first); returns how many
    were new."""
    adopted = 0
    for session in memory.store.list_sessions(limit=None):
        scope = memory.scope_of_session(session.session_id).wire
        for record in memory.store.list_session_memories(session.session_id, limit=10_000):
            adopted += int(_adopt_one(knowledge, record, scope))
    return adopted


def build_memory_architecture(*, config: Config, memory: Any, orchestrator: Any, gemini: Any,
                              server: Any, tools: Any = None, runs: Any = None,
                              usage: Any = None) -> MemoryArchServices:
    """Open ``<memory_root>/arch.db`` (key: the memory master key's ``memory-arch`` purpose
    key, Keychain-backed), wire the orchestrator, the ``artifact`` tool, the executor hooks
    (effect journal, table capture) and the UI-only ``context.*`` / ``arch.*`` RPCs. A store that
    can't open degrades to today's behavior (no manifests, no artifacts), never a failed start."""
    from agent_host.adapters.storage.arch_store import ArchStore
    from agent_host.contracts.ports.memory_arch import ArchStoreUnavailable
    from agent_host.core.knowledge.flags import ArchFlags
    from agent_host.core.use_cases.manage_memory_arch import MemoryArchUseCases

    store: Any = None
    try:
        store = ArchStore(config.memory_root, key=memory.store.purpose_key("memory-arch"))
    except (ArchStoreUnavailable, ValueError) as exc:
        logger.warning("memory architecture store unavailable: %s", exc)
    services = MemoryArchServices(store=store, gemini_client=gemini)
    services.flags = ArchFlags(store)
    composer = getattr(memory, "_composer", None)
    if composer is not None:
        composer.structured = services.flags.enabled("structured_context")
        composer.discourse = services.flags.enabled("discourse_state")
    orchestrator.set_memory_arch(services)
    if store is not None and tools is not None:
        _wire_artifacts(services, store=store, memory=memory, tools=tools, runs=runs,
                        gemini=gemini)
    if store is not None and runs is not None and services.flags.enabled("durable_runs"):
        _wire_durable_runs(services, store=store, runs=runs, gemini=gemini)
    if store is not None and callable(getattr(store, "purge_ended_runs", None)):
        _wire_store_maintenance(services, store)
    services.runs = runs
    if store is not None and hasattr(memory, "set_recall_governor"):
        _wire_knowledge(services, store=store, memory=memory)
    if callable(getattr(getattr(memory, "store", None), "stale_semantic_ids", None)):
        _wire_reembedding(services, memory)
    ledger: Any = getattr(usage, "ledger", None)
    if store is not None and callable(getattr(ledger, "attach_journal", None)):
        # M1 (ADR-0003): ONE usage ledger, two views. Session 6's totals and this per-call
        # journal (encrypted in arch.db) come from the same reports and the same catalog.
        from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
        from agent_host.core.accounting.usage_journal import UsageJournal

        services.usage_journal = UsageJournal(store, DEFAULT_CATALOG)
        ledger.attach_journal(services.usage_journal)
    # A chat's usage includes its delegated agents (Session 3's lead + workers), rolled up.
    if callable(getattr(ledger, "set_helper_sources", None)) and \
            callable(getattr(runs, "lead_session_of", None)):
        ledger.set_helper_sources(lead_of=runs.lead_session_of,
                                  helpers_of=runs.helper_sessions_of)

    def fresh_window(session_id: str) -> bool:
        """Compact Now on an idle chat: its next window starts after its latest exchange."""
        latest = memory.store.list_recent_messages(session_id, limit=2)
        if not latest or store is None:
            return False
        store.put_doc(f"window-floor:{session_id}", {"turn": int(latest[0].turn_index)})
        return True

    def window_floor(session_id: str) -> int | None:
        if store is None:
            return None
        try:
            doc = store.get_doc(f"window-floor:{session_id}")
        except Exception:
            return None
        turn = doc.get("turn") if doc else None
        return turn if isinstance(turn, int) else None

    if callable(getattr(memory, "set_window_floor_source", None)):
        memory.set_window_floor_source(window_floor)
    use_cases = MemoryArchUseCases(
        manifests=services.manifests, flags=services.flags,
        on_flag=lambda name, value: _apply_flag(memory, name, value),
        compact_running=services.request_compaction if store is not None else None,
        fresh_window=fresh_window if store is not None else None,
        knowledge=services.knowledge, session_title=lambda session_id: str(
            getattr(memory.get_session(session_id), "title", "") or ""),
        projects=lambda: [(str(p.project_id), p.name) for p in getattr(
            getattr(orchestrator, "_project_store", None), "list_projects", lambda: [])()],
        usage_journal=services.usage_journal)
    for name, handler in use_cases.handlers().items():
        server.register_handler(name, handler)
    return services


def _wire_reembedding(services: MemoryArchServices, memory: Any, *, batch: int = 32,
                      busy_s: float = 20.0, idle_s: float = 300.0) -> None:
    """ADR-0006: rows another embedding generation made are re-embedded here, off the prompt
    path, ``batch`` at a time through the held and reported request path (the daily limit and
    the meter see each call); a pass that finds nothing, or fails, waits ``idle_s``."""
    import asyncio

    from agent_host.memory.generations import rebuild_stale_vectors

    async def loop() -> None:
        pause = busy_s
        while True:
            await asyncio.sleep(pause)
            try:
                settled = await asyncio.to_thread(rebuild_stale_vectors, memory, max_rows=batch)
            except Exception as exc:     # down, at the limit, or a store error: later
                logger.info("re-embedding paused: %s", type(exc).__name__)
                settled = 0
            pause = busy_s if settled else idle_s

    try:
        services.reembed = asyncio.get_running_loop().create_task(loop())
    except RuntimeError:                 # no loop (tests building the services directly)
        services.reembed = None


def _wire_knowledge(services: MemoryArchServices, *, store: Any, memory: Any) -> None:
    """M3: L3 over the existing memory store (recall governance, adoption, the move rule), and
    the one-time migration of what the store already holds, in the background."""
    import asyncio

    from agent_host.core.knowledge.knowledge import KnowledgeService

    services.knowledge = KnowledgeService(store, store, legacy=memory)
    govern_recall(memory, services.knowledge)

    async def migrate() -> None:
        try:
            adopted = await asyncio.to_thread(adopt_legacy_memories, memory, services.knowledge)
            if adopted:
                logger.info("memory governance: adopted %d existing memories", adopted)
        except Exception:
            logger.warning("memory governance migration paused; it resumes next start",
                           exc_info=True)

    try:
        services.migration = asyncio.get_running_loop().create_task(migrate())
    except RuntimeError:          # no loop (tests building the services directly)
        services.migration = None


def _wire_store_maintenance(services: MemoryArchServices, store: Any, *,
                            first_s: float = 30.0, every_s: float = 6 * 3600.0) -> None:
    """arch.db retention (the integrator's store audit): aged captured tables and archived tool
    results, usage journal rows past 13 months and long-ended runs, swept off the loop shortly
    after start and then every few hours. A failed sweep just waits for the next one."""
    import asyncio
    import time

    from agent_host.adapters.storage.arch_store import store_maintenance

    async def loop() -> None:
        pause = first_s
        while True:
            await asyncio.sleep(pause)
            pause = every_s
            try:
                removed = await asyncio.to_thread(store_maintenance, store,
                                                  now_ms=time.time_ns() // 1_000_000)
                if any(removed.values()):
                    logger.info("arch store retention: %s", removed)
            except Exception as exc:
                logger.warning("arch store retention skipped: %s", type(exc).__name__)

    try:
        services.maintenance = asyncio.get_running_loop().create_task(loop())
    except RuntimeError:                 # no loop (tests building the services directly)
        services.maintenance = None


def _wire_durable_runs(services: MemoryArchServices, *, store: Any, runs: Any,
                       gemini: Any) -> None:
    """Session 7, M2 (ADR-0010): every run checkpoint is kept in L2 with its exact native
    conversation; runs that were working when the app closed come back STOPPED and resumable;
    effects they had started without a recorded result are marked outcome-unknown."""
    import asyncio

    from agent_host.adapters.llm.gemini_continuation import GeminiContinuationCodec
    from agent_host.core.execution.effects import EffectJournal
    from agent_host.core.knowledge.task_state import RunDurability

    durable = RunDurability(store, store, GeminiContinuationCodec(),
                            default_model=lambda: str(getattr(gemini, "model_name", "") or ""))
    from dataclasses import replace as _replace

    journal = EffectJournal(store, request_id=lambda: "")
    records = []
    for record in durable.restorable():
        # The step in flight when the app closed is in the effect journal (intent recorded,
        # no receipt): the resumed run is told its outcome is unknown.
        unknown = journal.mark_unknown_after_restart(record.run_id)
        records.append(_replace(record, pending_calls=(*record.pending_calls, *unknown)))
    restored = set(runs.restore(records))
    for record in records:                    # every record read is released (Session 1's audit)
        if record.run_id in restored:
            durable.mark_restored(record.run_id)
        else:
            logger.info("a run couldn't come back after the restart (%s)",
                        record.note or "its saved state couldn't be used")
            durable.mark_lost(record.run_id)
    runs.set_durability(durable)
    services.durable = durable

    async def pump() -> None:
        while True:
            await asyncio.sleep(1.0)
            try:
                await durable.flush()
            except Exception:
                logger.warning("durable run flush failed", exc_info=True)

    try:
        services.durable_pump = asyncio.get_running_loop().create_task(pump())
    except RuntimeError:          # no loop (tests building the services directly)
        services.durable_pump = None


def _apply_flag(memory: Any, name: str, value: bool) -> None:
    composer = getattr(memory, "_composer", None)
    if name == "structured_context" and composer is not None:
        composer.structured = value
    if name == "discourse_state" and composer is not None:
        composer.discourse = value


def persist_allowed_for(memory: Any) -> Any:
    """Whether the running prompt may keep its content on disk (captured tables, compaction
    archives): only when both the request and the chat's stored mode are ON (the strictest
    wins; a temporary or this-chat-only chat keeps nothing). A failed lookup says no."""
    from agent_host.contracts.types.accounting import current_prompt_identity
    from agent_host.memory.types import MemoryMode

    def allowed() -> bool:
        identity = current_prompt_identity()
        if identity is None:
            return True          # not a prompt (startup work): nothing of a chat is involved
        if identity.memory_mode != "on":
            return False
        try:
            session = memory.get_session(identity.session_id)
        except Exception:
            return False
        return session is not None and session.memory_mode == MemoryMode.ON
    return allowed


def _scope_resolver(memory: Any, runs: Any) -> Any:
    from agent_host.contracts.types.accounting import current_prompt_identity
    from agent_host.contracts.types.projects import scope_for_workspace
    from agent_host.contracts.types.runs import run_id_of

    def scope_for(request_id: str) -> str:
        run_id = run_id_of(request_id)
        if run_id is not None and runs is not None:
            try:
                return scope_for_workspace(runs.get(run_id).spec.workspace_id).wire
            except LookupError:
                pass
        identity = current_prompt_identity()
        session_scope = getattr(memory, "scope_of_session", None)
        if identity is not None and callable(session_scope):
            try:
                return str(session_scope(identity.session_id).wire)   # Session 4's projects
            except Exception:
                return "general"
        return identity.scope if identity is not None else "general"
    return scope_for


def _wire_artifacts(services: MemoryArchServices, *, store: Any, memory: Any, tools: Any,
                    runs: Any, gemini: Any) -> None:
    """Session 7, M4/M6-M8: exact table work, typed plans, semantic reuse and procedures,
    reachable through the ``artifact`` tool; effects journaled and big tables captured at the
    one executor; Notes filled from an artifact without the model retyping it."""
    from datetime import date
    from decimal import Decimal

    from agent_host.adapters.tools.artifact import ArtifactPlugin
    from agent_host.adapters.tools.manage_notes.handler import set_note_artifact_renderer
    from agent_host.contracts.types.accounting import BillingQuantities, current_prompt_identity
    from agent_host.contracts.types.memory_arch import ModelConfig
    from agent_host.core.accounting.price_catalog import DEFAULT_CATALOG
    from agent_host.core.execution import table_ops
    from agent_host.core.execution.artifacts import ArtifactError, ArtifactStore
    from agent_host.core.execution.effects import EffectJournal
    from agent_host.core.execution.plan_service import PlanService
    from agent_host.core.execution.procedures import ProcedureRegistry
    from agent_host.core.execution.semantic_results import SemanticResultService
    from agent_host.core.execution.tool_hooks import ToolHooks, files_reader
    from agent_host.observability import get_request_context

    flags = services.flags
    files_plugin = tools.get("files")

    def source_allowed(path: str) -> bool:
        """The files tool's own rule, read live (grants change at run time): a table made
        from a file stays readable only while that file is still allowed and not blocked."""
        from agent_host.adapters.tools._path_security import normalize_user_path
        from agent_host.contracts.types.result import Success

        if files_plugin is None:
            return False
        checked = normalize_user_path(path, allowed_roots=files_plugin.allowed_roots,
                                      must_exist=False, blocked=getattr(files_plugin,
                                                                        "_blocked", None))
        return isinstance(checked, Success)

    artifacts = ArtifactStore(store, source_allowed=source_allowed)
    semantic = SemanticResultService(
        store, store, family_enabled=lambda _family: flags.enabled("semantic_reuse"))
    services.semantic = semantic

    def model_config() -> ModelConfig:
        identity = current_prompt_identity()
        name = identity.model if identity is not None and identity.model else \
            str(getattr(gemini, "model_name", "") or "unknown")
        return ModelConfig("gemini", name, reasoning=identity.reasoning if identity else "default")

    def estimate_usd(tokens_in: int, tokens_out: int) -> Decimal:
        priced = DEFAULT_CATALOG.price(BillingQuantities(ordinary_input=tokens_in,
                                                         output=tokens_out),
                                       provider="gemini", model=model_config().model,
                                       on=date.today())
        return priced.total

    scope_for = _scope_resolver(memory, runs)
    plans = PlanService(artifacts, semantic, model_config,
                        optimize=flags.enabled("incremental_recompute"))
    procedures = ProcedureRegistry(store) if flags.enabled("procedures") else None
    tools.register(ArtifactPlugin(store=artifacts, plans=plans, scope_for=scope_for,
                                  procedures=procedures, estimate_usd=estimate_usd))

    def request_id() -> str:
        return str(get_request_context().get("request_id") or "")

    def resolve_path(raw: str) -> str | None:
        from agent_host.adapters.tools._path_security import normalize_user_path
        from agent_host.contracts.types.result import Success

        if files_plugin is None or not raw:
            return None
        checked = normalize_user_path(raw, allowed_roots=files_plugin.allowed_roots,
                                      must_exist=False,
                                      blocked=getattr(files_plugin, "_blocked", None))
        return str(checked.value) if isinstance(checked, Success) else None

    persist_allowed = persist_allowed_for(memory)
    services.persist_allowed = persist_allowed
    tools.set_hooks(ToolHooks(
        journal=EffectJournal(store, request_id=request_id), artifacts=artifacts,
        scope_for=scope_for, request_id=request_id,
        capture_enabled=lambda: flags.enabled("artifact_capture"),
        resolve_path=resolve_path, persist_allowed=persist_allowed,
        continue_read=files_reader(tools)))

    def render_note(session_id: str, artifact_id: str, fmt: str) -> str | None:
        session_scope = getattr(memory, "scope_of_session", None)
        scope = "general"
        if callable(session_scope):
            try:
                scope = str(session_scope(session_id).wire)
            except Exception:
                scope = "general"
        try:
            _meta, table = artifacts.load(artifact_id, scope=scope)
        except ArtifactError:
            return None
        return table_ops.render(table, fmt=fmt if fmt in ("markdown", "csv") else "markdown")

    set_note_artifact_renderer(render_note)
    services.artifacts = artifacts

    # Adaptive compaction (M5): finished tool results archived exactly, structural only.
    from agent_host.adapters.llm.gemini_compaction import GeminiNativeHistory
    from agent_host.contracts.types.memory_arch import EvidenceKind
    from agent_host.contracts.types.usage import add_usage_observer
    from agent_host.core.context.compaction import CompactionService

    def archive(data: bytes) -> Any:
        return store.put(scope=scope_for(request_id()), kind=EvidenceKind.COMPACTION_INPUT,
                         data=data, media_type="application/json")

    services.compactor = CompactionService(GeminiNativeHistory(), archive)
    add_usage_observer(services.observe_usage)


# ---- run_server wiring, moved out of main.py unchanged (pinned by test_main_wiring_pin) --------
# Each helper logs through the logger main.py passes in, so log records keep their source.


def build_reliability(config: Any) -> tuple[Any, Any, Any, Any, Any, Any, Any]:
    """The event bus and request reliability stores: (event_bus, request_lifecycle,
    outbound_queue, tool_circuit_breaker, tool_idempotency_store, operation_journal,
    runtime_self_check)."""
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
    from agent_host.memory.outbox_journal import remove_retired_outbox_journal

    # The outbox keeps no journal now; the first start removes the old one (never a backup).
    try:
        if remove_retired_outbox_journal(reliability_root):
            logging.getLogger(__name__).info("Removed the retired outbox journal")
    except (OSError, ValueError) as exc:
        logging.getLogger(__name__).warning(
            "Couldn't remove the retired outbox journal (%s); it is no longer used",
            type(exc).__name__)
    outbound_queue = OutboundMessageQueue()
    tool_circuit_breaker = ToolCircuitBreaker()
    tool_idempotency_store = ToolIdempotencyStore()
    operation_journal = OperationJournal(reliability_root / "operation_journal.jsonl")
    runtime_self_check = RuntimeSelfCheck(
        lifecycle=request_lifecycle,
        active_store=active_request_store,
        circuit_breaker=tool_circuit_breaker,
    )
    return (event_bus, request_lifecycle, outbound_queue, tool_circuit_breaker,
            tool_idempotency_store, operation_journal, runtime_self_check)


def build_mode_handler_factory() -> Callable[[Any, dict], Any]:
    """Mode handler factory (F2: DI): Plan, Teacher, else Direct."""
    from agent_host.adapters.modes.direct import DirectModeHandler
    from agent_host.adapters.modes.plan import PlanModeHandler
    from agent_host.adapters.modes.teacher import TeacherModeHandler
    from agent_host.contracts.types.domain import ExecutionMode

    def _create_mode_handler(execution_mode: ExecutionMode, context: dict) -> Any:
        if execution_mode == ExecutionMode.PLAN:
            return PlanModeHandler(**{
                k: v for k, v in context.items()
                if k in ("is_followup", "requires_file_plan", "discovery_budget", "allowed_tools")
            })
        elif execution_mode == ExecutionMode.TEACHER:
            return TeacherModeHandler(**{
                k: v for k, v in context.items()
                if k in ("memory_manager", "send_status", "session_id")
            })
        else:
            return DirectModeHandler()

    return _create_mode_handler


def build_use_cases(*, memory_manager: Any, ipc_bridge: Any, runtime: Any,
                    db_timeout_seconds: float, audit_logger: Any, event_bus: Any,
                    gemini_client: Any) -> tuple[Any, Any, Any, Any]:
    """The session / notes / memory / models use cases, then the audit event subscriber
    (event bus → audit trail): (session_uc, notes_uc, memory_uc, models_uc)."""
    from agent_host.core.services.prompt_service import _format_exception_message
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

    from agent_host.core.subscribers.audit_subscriber import AuditEventSubscriber
    audit_subscriber = AuditEventSubscriber(audit_logger)
    audit_subscriber.register(event_bus)
    return session_uc, notes_uc, memory_uc, models_uc


def build_ipc_meta_handlers(*, reload_manager: Any, ipc_bridge: Any,
                            log: logging.Logger) -> tuple[Any, Any, Any]:
    """The reload, version and ipc.ack handlers: (handle_reload, handle_version,
    handle_ipc_ack)."""
    import json

    from agent_host.ipc.hot_reload import is_hot_reload_enabled
    from agent_host.ipc.protocol import (
        PROTOCOL_VERSION,
        ErrorMessage,
        IncomingRequest,
        ResultMessage,
        SystemMessage,
    )
    from agent_host.ipc.server import ClientConnection

    async def handle_reload(request: IncomingRequest, client: ClientConnection) -> None:
        """Handles reload requests from the SwiftUI frontend."""
        request_id = request.id
        trigger = request.params.get("trigger", "ipc")

        log.info(f"Reload requested via IPC (trigger: {trigger})")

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
            log.info(f"Reload complete. New version: {reload_manager.version}")
        else:
            log.error(f"Reload failed: {event.error}")

    async def handle_version(request: IncomingRequest, client: ClientConnection) -> None:
        """Handles version requests - returns protocol and code version."""
        version_msg = SystemMessage.version_info(
            request.id,
            protocol_version=PROTOCOL_VERSION,
            code_version=reload_manager.version,
            features=[
                "auth.hello",
                "shell.install_protection.v1",
                "system.approval_events",
                "result.usage",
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
                "session.set_project",
                "session.delete",
                "session.delete_many",
                "memory.list",
                "memory.delete",
                "notes.list",
                "notes.create",
                "notes.update",
                "notes.delete",
                "notes.list_versions",
                "system.session_events",
                "system.notes_events",
                "system.memory_events",
            ],
        )
        await client.send(version_msg.to_bytes())

    async def handle_ipc_ack(request: IncomingRequest, client: ClientConnection) -> None:
        """Answer an older client's acknowledgement. Nothing tracks acks any more (2026-10-27),
        so this changes nothing and always says so."""
        message_id = request.params.get("message_id")
        if not isinstance(message_id, str) or not message_id.strip():
            await client.send(
                ErrorMessage.invalid_request(
                    request.id,
                    "Missing message_id for ipc.ack",
                ).to_bytes()
            )
            return
        await client.send(
            ResultMessage.create(
                request.id,
                json.dumps({"acked": False, "message_id": message_id.strip()}),
            ).to_bytes()
        )

    return handle_reload, handle_version, handle_ipc_ack


def register_computer_use(server: Any, infra: Any) -> None:
    # Live computer use (docs/computer-use-live-protocol.md): the app answers
    # perceive/act with screen_state/act_result; owner input arrives as
    # control/steer (and tool.confirm for guard cards). The session reasons on the
    # owner's selected model through the existing Gemini client.
    server.register_handler("computer.screen_state", infra.handle_computer_screen_state)
    server.register_handler("computer.act_result", infra.handle_computer_act_result)
    server.register_handler("computer.control", infra.handle_computer_control)
    server.register_handler("computer.steer", infra.handle_computer_steer)
    server.register_handler("computer.feedback", infra.handle_computer_feedback)
    server.register_handler("computer.start", infra.handle_computer_start)
    server.register_handler("computer.stop", infra.handle_computer_stop)
    # Ruling 76: push-to-talk transcripts arrive only as computer.steer{kind:"say"}.


def register_chat_data(server: Any, *, session_uc: Any, models_uc: Any, memory_uc: Any,
                       notes_uc: Any) -> None:
    """Sessions, models, memory and notes, in their registration order."""
    server.register_handler("session.create", session_uc.handle_create)
    server.register_handler("session.list", session_uc.handle_list)
    server.register_handler("session.list_since", session_uc.handle_list_since)
    server.register_handler("session.history", session_uc.handle_history)
    server.register_handler("session.history_page", session_uc.handle_history_page)
    server.register_handler("models.list", models_uc.handle_list)
    server.register_handler("session.set_mode", session_uc.handle_set_mode)
    server.register_handler("session.rename", session_uc.handle_rename)
    server.register_handler("session.set_project", session_uc.handle_set_project)  # Projects (Session 4)
    server.register_handler("session.delete", session_uc.handle_delete)
    server.register_handler("session.delete_many", session_uc.handle_delete_many)
    server.register_handler("memory.list", memory_uc.handle_list)
    server.register_handler("memory.delete", memory_uc.handle_delete)
    server.register_handler("notes.list", notes_uc.handle_list)
    server.register_handler("notes.create", notes_uc.handle_create)
    server.register_handler("notes.update", notes_uc.handle_update)
    server.register_handler("notes.delete", notes_uc.handle_delete)
    server.register_handler("notes.list_versions", notes_uc.handle_list_versions)


def build_startup_workers(*, runtime_self_check: Any, db_metrics_interval_seconds: float,
                          plan_mode_nlp_state: dict[str, Any], preload: Callable[[Any], Any],
                          log: logging.Logger) -> tuple[Any, Any, Any]:
    """run_server's background coroutines: (db_metrics_reporter, runtime_self_check_reporter,
    plan_mode_nlp_preload_worker). ``preload`` is main's _preload_plan_mode_nlp_classifier."""
    import asyncio
    import time

    from agent_host.core.services.prompt_service import _format_exception_message
    from agent_host.memory.store import get_db_metrics_snapshot

    async def _db_metrics_reporter() -> None:
        while True:
            await asyncio.sleep(max(1.0, db_metrics_interval_seconds))
            snapshot = get_db_metrics_snapshot()
            log.info(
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
            snapshot = await runtime_self_check.run_once_async()
            log.info(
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
            model_name = await asyncio.to_thread(preload, log)
            plan_mode_nlp_state["ready"] = True
            plan_mode_nlp_state["error"] = None
            log.info(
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
            log.error(
                "Plan clarification classifier warmup failed: %s",
                plan_mode_nlp_state["error"],
            )
        finally:
            preload_ms = (time.perf_counter() - started) * 1000.0
            log.info(
                "plan_mode_nlp_preload_complete",
                extra={
                    "component": "plan_mode_nlp_preload",
                    "method": "startup",
                    "duration_ms": round(preload_ms, 3),
                    "error_type": None if plan_mode_nlp_state["ready"] else "RuntimeError",
                    "error_message": plan_mode_nlp_state["error"],
                },
            )

    return _db_metrics_reporter, _runtime_self_check_reporter, _plan_mode_nlp_preload_worker
