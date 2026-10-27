"""Composition-root builders for the tool plugins (used by main.py).

Extracted from main.py to keep the entry point compact; both builders fail
closed on any plugin init or health problem."""

from __future__ import annotations

import os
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


def build_approval_wiring(
    ipc_bridge: Any, pending_tool_confirmations: dict, *, timeout_s: float,
    clock: Any = None, audit: Any = None, timeout_exempt: Any = None, audit_record: Any = None,
) -> tuple[Any, dict[str, tuple[str, bool]], Any]:
    """Owner approvals (T0): the port, its shared answer table and the per-action
    request_permission classifier. Tools register their classes on the classifier."""
    from agent_host.adapters.ipc_approval import IPCApprovalPort, PluginPermissionClassifier
    from agent_host.adapters.tools.files import FilesPlugin

    approval_responses: dict[str, tuple[str, bool]] = {}
    port = IPCApprovalPort(
        ipc_bridge, pending_tool_confirmations, approval_responses, timeout_s=timeout_s,
        clock=clock, audit=audit, audit_record=audit_record,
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
        files_plugin = async_plugins.get("files")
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


def build_background(config: Config, runs: Any, broadcast: Any, record_audit: Any, clock: Any
                     ) -> tuple[Any, Any]:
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
    service = BackgroundService(runs, Inbox(clock=clock), store, clock=clock, audit=record)
    use_cases = BackgroundUseCases(service=service, broadcast=broadcast)
    service.set_publisher(use_cases.publish, running_changed=use_cases.publish_running)
    return service, use_cases


def register_skills_and_background(*, server: Any, skill_service: Any, run_manager: Any,
                                   orchestrator: Any, approval_port: Any, runtime: Any,
                                   ipc_bridge: Any, timeout_seconds: float, config: Config,
                                   record_audit: Any, clock: Any) -> Any:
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
                                         record_audit, clock)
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
            add_usage_observer, add_usage_progress_observer,
        )

        await self.ledger.start()
        add_usage_observer(self.ledger.record)
        add_usage_progress_observer(self.ledger.progress)

    async def stop(self) -> None:
        from agent_host.contracts.types.usage import (
            remove_usage_observer, remove_usage_progress_observer,
        )

        remove_usage_progress_observer(self.ledger.progress)
        remove_usage_observer(self.ledger.record)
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
        if self.helper_caps is not None:
            await asyncio.to_thread(self.helper_caps.load)
        if self.archive is not None:
            await asyncio.to_thread(self.archive.load)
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
        if self.delegation is not None:
            await self.delegation.close()
        if self.layouts is not None:
            await self.layouts.settle()
        if self.mission is not None:
            await self.mission.close()
        install_model_call_guard(None)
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
    uc = MissionUseCases(spend=spend, owner_auth=owner_auth, audit=audit_logger, clock=clock,
                         runs=run_manager, layouts=layouts, mission=mission, facts=facts,
                         best_of=best_of, helper_caps=helper_caps, history=history)
    return MissionServices(spend=spend, handlers=uc.handlers(), runs=run_manager,
                           layout_store=layout_store, layouts=layouts, mission=mission,
                           facts=facts, best_of=best_of, delegation=delegation,
                           helper_caps=helper_caps, archive=archive, history=history)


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
    return delegation


def build_agent_runs(*, config: Config, infra: Any, orchestrator: Any, memory_manager: Any,
                     tool_executor: Any, active_prompt_tasks: dict[str, Any], runtime: Any,
                     record_audit: Any, clock: Any, spend_gate: Any,
                     tool_timeout_seconds: float, ipc_bridge: Any) -> tuple[Any, Any, Any]:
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

    # Session 6: the owner's parallel chats and the runs share one governor. Runs count the
    # owner's working chats as load; a chat finishing admits the next queued run.
    chat_admission = infra.chat_admission
    run_manager = RunManager(
        executor=PromptRunExecutor(
            handle_prompt=infra.handle_prompt, handle_cancel=infra.handle_cancel,
            memory=memory_manager, active_tasks=active_prompt_tasks),
        governor=ConcurrencyGovernor(), clock=clock, audit=record_run_audit,
        computer_steer=infra.steer_live_computer, undo_file=undo_run_file,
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
