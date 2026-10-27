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
    permission_classifier.register("shell", plugin.permission_class)
    plan_mode_allowed_tools.add("shell")

    handlers = ShellIPCHandlers(client, allow_store)
    server.register_handler("shell.output", handlers.handle_output)
    server.register_handler("shell.done", handlers.handle_done)
    server.register_handler("shell.stop", handlers.handle_app_stop)
    server.register_handler("shell.jobs", handlers.handle_jobs)
    server.register_handler("shell.allow_list", handlers.handle_allow_list)
    server.register_handler("shell.allow_remove", handlers.handle_allow_remove)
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


def build_skill_service(config: Config, audit: Any, clock: Any) -> Any:
    """Skills (Session 2): global skills in ``~/.aiagent/skills`` plus each granted folder's
    ``.aiagent/skills``. The owner's toggles and approvals live beside the audit log, in the
    always-blocked state folder the agent can't write."""
    from agent_host.adapters.skills.github import GitHubSkillFetcher
    from agent_host.adapters.skills.library import FileSkillLibrary
    from agent_host.adapters.skills.state_store import JsonSkillStateStore
    from agent_host.core.skills.service import SkillService

    library = FileSkillLibrary(Path.home() / ".aiagent" / "skills",
                               lambda: list(config.allowed_roots))
    store = JsonSkillStateStore(Path(config.audit_log_path).parent / "skills-state.json")
    return SkillService(library, store, clock=clock, audit=getattr(audit, "log_event", None),
                        fetcher=GitHubSkillFetcher(client_factory=github_import_client))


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


def build_background(config: Config, runs: Any, broadcast: Any, audit: Any, clock: Any
                     ) -> tuple[Any, Any]:
    """Background tasks and the Inbox (Session 2) over the run manager. The Inbox is kept
    beside the audit log, in the always-blocked state folder."""
    from agent_host.adapters.background.inbox_store import JsonInboxStore
    from agent_host.core.background.inbox import Inbox
    from agent_host.core.background.service import BackgroundService
    from agent_host.core.use_cases.manage_background import BackgroundUseCases

    async def record(event: str, data: dict[str, Any]) -> None:
        log = getattr(audit, "log_event", None)
        if callable(log):
            log(event, data)

    store = JsonInboxStore(Path(config.audit_log_path).parent / "inbox.json")
    service = BackgroundService(runs, Inbox(clock=clock), store, clock=clock, audit=record)
    use_cases = BackgroundUseCases(service=service, broadcast=broadcast)
    service.set_publisher(use_cases.publish)
    return service, use_cases
