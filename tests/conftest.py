"""Pytest configuration and shared fixtures."""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import pwd
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent

# ---------------------------------------------------------------------------
# Environment isolation
# ---------------------------------------------------------------------------
# The developer's ``.env`` (and anything exported in their shell) must never
# reach the test process. ``agent_host.main.main()`` calls ``load_dotenv()``,
# which writes straight into ``os.environ`` (monkeypatch cannot undo that), so
# one test driving ``main()`` used to leak production settings such as
# ``AI_AGENT_UNIFIED_PLANNING_HASH_PIN_STORE`` into every later test, and the
# planner tests then rotated sentinel hashes into the tracked hash-pin store.
#
# 1. ``PYTHON_DOTENV_DISABLED`` makes python-dotenv (>=1.2) skip every
#    ``load_dotenv()`` call, including in subprocesses spawned by tests.
# 2. Inherited ``AI_AGENT_*`` and credential variables are scrubbed up front.
# 3. ``isolate_writable_state`` (autouse) re-applies the scrub per test and
#    points every writable store at a throwaway directory.
# 4. ``pytest_sessionstart``/``pytest_sessionfinish`` fail the run if the suite
#    modified a tracked security artefact in the repo.
os.environ["PYTHON_DOTENV_DISABLED"] = "1"

_SCRUBBED_ENV_PREFIXES = ("AI_AGENT_",)
_SCRUBBED_ENV_NAMES = frozenset(
    {
        "GOOGLE_API_KEY",
        "GEMINI_API_KEY",
        "GOOGLE_GENAI_USE_VERTEXAI",
        "GOOGLE_CLOUD_PROJECT",
        "GOOGLE_CLOUD_LOCATION",
    }
)


# Test-harness switches, not app settings: they must survive the scrub.
_KEPT_ENV_NAMES = frozenset({"AI_AGENT_SKIP_PERF"})


def _is_scrubbed_env_name(name: str) -> bool:
    if name in _KEPT_ENV_NAMES:
        return False
    return name.startswith(_SCRUBBED_ENV_PREFIXES) or name in _SCRUBBED_ENV_NAMES


for _name in [n for n in os.environ if _is_scrubbed_env_name(n)]:
    os.environ.pop(_name, None)

_GUARDED_DIGESTS_KEY = pytest.StashKey[dict[str, str]]()

# Tracked files that hold security state; the suite must never write to them.
GUARDED_GLOBS = (
    ".ai-agent-security/**/*",
    "agent_host/adapters/tools/browse_web/data/*.json",
)


def guarded_file_digests(root: Path = REPO_ROOT) -> dict[str, str]:
    """Return ``{relative_path: sha256}`` for every guarded security file."""
    digests: dict[str, str] = {}
    for pattern in GUARDED_GLOBS:
        for path in sorted(root.glob(pattern)):
            if path.is_file():
                digests[path.relative_to(root).as_posix()] = hashlib.sha256(
                    path.read_bytes()
                ).hexdigest()
    return digests


def pytest_sessionstart(session: pytest.Session) -> None:
    # Python 3.13 otherwise lets pytest-asyncio's policy snapshot create an
    # unused default loop, which AnyIO later replaces without owning its cleanup.
    # Each test runner must create and close its own loop instead.
    asyncio.set_event_loop(None)
    session.config.stash[_GUARDED_DIGESTS_KEY] = guarded_file_digests()


def pytest_sessionfinish(session: pytest.Session, exitstatus: int) -> None:
    before = session.config.stash.get(_GUARDED_DIGESTS_KEY, None)
    if before is None:
        return
    after = guarded_file_digests()
    changed = sorted(
        name for name in set(before) | set(after) if before.get(name) != after.get(name)
    )
    if not changed:
        return
    message = "TEST ISOLATION BREACH: the suite modified tracked security files: " + ", ".join(
        changed
    )
    reporter = session.config.pluginmanager.get_plugin("terminalreporter")
    if reporter is not None:
        reporter.write_line(message, red=True, bold=True)
    else:  # pragma: no cover
        print(message, file=sys.stderr)
    session.exitstatus = pytest.ExitCode.TESTS_FAILED


@pytest.fixture(scope="session")
def isolated_webkit_program(tmp_path_factory):
    """Discover/copy program code before per-test HOME changes; never launch here."""
    from playwright.sync_api import sync_playwright
    from tests.browser_runtime import copy_webkit_program

    with sync_playwright() as driver:
        installed = Path(driver.webkit.executable_path)
    copied = None
    if installed.name == "pw_run.sh" and installed.is_file():
        base = tmp_path_factory.mktemp("webkit-program")
        copied = copy_webkit_program(installed, base / installed.parent.name)

    def executable_copy(executable: str) -> str:
        path = Path(executable)
        if (copied is not None and path.name == installed.name
                and path.parent.name == installed.parent.name):
            return str(copied)
        return executable  # preserve genuine missing-install/fake-launch errors
    return executable_copy


@pytest.fixture(autouse=True)
def isolate_writable_state(monkeypatch: pytest.MonkeyPatch, tmp_path_factory,
                           isolated_webkit_program) -> Path:
    """Block .env loading and point every writable store at a throwaway dir.

    Uses ``tmp_path_factory`` rather than ``tmp_path`` so the isolation dirs do
    not show up inside the per-test ``tmp_path`` that many tests use as a
    search root or allowed root.
    """
    for name in [n for n in os.environ if _is_scrubbed_env_name(n)]:
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("PYTHON_DOTENV_DISABLED", "1")
    # D-07 also protects the passwd home when HOME differs. Tests never resolve
    # real owner dotfiles: account-home coverage supplies synthetic passwd data.
    monkeypatch.setattr(
        "agent_host.adapters.tools._path_security.account_homes", lambda: (),
    )

    state_dir = tmp_path_factory.mktemp("isolated-state")
    # Native frameworks must use the same throwaway home as parser processes.
    # The production worker allowlist preserves these explicit isolation settings.
    from agent_host.adapters.tools.files import process as file_process
    from agent_host.adapters.tools.browse_web import render as browser_render

    native_home = state_dir / "native-home"
    native_home.mkdir()
    # Direct Config(...) uses dataclass factories rather than Config.from_env.
    # Environment-only store overrides therefore do not isolate its defaults.
    # Use a real temporary HOME so Python defaults, subprocesses and native
    # frameworks agree. Tests can still replace HOME with their synthetic paths.
    monkeypatch.setenv("HOME", str(native_home))
    monkeypatch.setenv("CFFIXED_USER_HOME", str(native_home))
    monkeypatch.setenv("__CFPREFERENCES_AVOID_DAEMON", "1")
    owner_home = pwd.getpwuid(os.getuid()).pw_dir
    # Worktrees may reuse the interpreter installed in a different checkout.
    # Allow that exact environment's code read-only, never its parent checkout
    # or owner data. Resolving its executable also needs ancestor metadata.
    code_roots = {REPO_ROOT, Path(sys.prefix), Path(sys.prefix).resolve()}
    metadata_roots = {parent for root in code_roots for parent in root.parents}
    ancestors = " ".join(
        f"(literal {json.dumps(str(p))})" for p in sorted(metadata_roots)
    )
    code_reads = "".join(
        f'(allow file-read* (subpath {json.dumps(str(root))}))'
        for root in sorted(code_roots)
    )
    native_home_guard = (
        f'(deny file* (subpath {json.dumps(owner_home)}))'
        f'(allow file-read-metadata {ancestors})'
        '(deny mach-lookup (global-name "com.apple.securityd"))'
    ) + code_reads
    monkeypatch.setattr(
        file_process, "_NO_NETWORK_PROFILE",
        '(version 1)(allow default)(deny network*)' + native_home_guard,
    )
    original_browser_launcher = browser_render._sandbox_launcher

    def isolated_browser_launcher(directory: Path, executable: str, port: int) -> Path:
        launcher = original_browser_launcher(directory, isolated_webkit_program(executable), port)
        profile = directory / "network.sb"
        # Keep the real proxy-only network sandbox and add test-only native home
        # containment before any browser process can start, even on regression.
        # The guard denies the owner's home, but WebKit itself lives in the owner's
        # Playwright cache: keep exactly that install folder readable (later rules win).
        browser_dir = Path(executable).resolve().parent
        browser_ancestors = " ".join(
            f"(literal {json.dumps(str(p))})" for p in browser_dir.parents)
        profile.write_text(
            profile.read_text() + native_home_guard
            + f'(allow file-read* (subpath {json.dumps(str(browser_dir))}))'
            + f'(allow file-read-metadata {browser_ancestors})'
            + '(deny mach-lookup (global-name "com.apple.cfprefsd.agent"))'
            + '(deny mach-lookup (global-name "com.apple.cfprefsd.daemon"))\n'
        )
        return launcher

    monkeypatch.setattr(browser_render, "_sandbox_launcher", isolated_browser_launcher)
    monkeypatch.setattr(
        "agent_host.adapters.tools.files.operation_engine.FileOperationEngine._trash_directory",
        staticmethod(lambda: state_dir / "Trash"),
    )
    monkeypatch.setenv("AI_AGENT_MEMORY_ROOT", str(state_dir / "memory"))
    monkeypatch.setenv("AI_AGENT_AUDIT_LOG_PATH", str(state_dir / "audit" / "audit.log"))
    monkeypatch.setenv("AI_AGENT_ARTIFACT_DIR", str(state_dir / "artifacts"))

    # Second guard: neuter the already-imported ``load_dotenv`` reference in
    # main.py even if PYTHON_DOTENV_DISABLED were ignored by a future dotenv.
    main_module = sys.modules.get("agent_host.main")
    if main_module is not None and hasattr(main_module, "load_dotenv"):
        monkeypatch.setattr(main_module, "load_dotenv", lambda *_a, **_k: False)
    return state_dir


@pytest.fixture(autouse=True)
def isolate_external_browser_rendering(monkeypatch):
    # Real WebKit tests use the renderer with an injected local origin. Existing
    # fake-fetch tests must never accidentally navigate a public website.
    from agent_host.adapters.tools.browse_web import handler
    from agent_host.adapters.tools.browse_web.render import RenderError

    def unavailable(*_args, **_kwargs):
        raise RenderError("External rendering disabled in isolated tests")

    monkeypatch.setattr(handler, "_render_for_extraction", unavailable)


@pytest.fixture
def schemas_dir() -> Path:
    """Return path to schemas directory."""
    return Path(__file__).parent.parent / "schemas"


@pytest.fixture
def fixtures_dir() -> Path:
    """Return path to golden test fixtures."""
    return Path(__file__).parent / "golden" / "fixtures"


@pytest.fixture
def mock_api_key() -> str:
    """Return a mock API key for testing."""
    return "test-api-key-12345"


@pytest.fixture(autouse=True)
def env_setup(isolate_writable_state, monkeypatch, mock_api_key):
    """Set up environment variables for tests (after the isolation scrub)."""
    monkeypatch.setenv("GOOGLE_API_KEY", mock_api_key)
    monkeypatch.setenv("AI_AGENT_ENV", "test")
    monkeypatch.setenv("AI_AGENT_IPC_AUTH_TOKEN", "test-ipc-auth-token")


@pytest.fixture(autouse=True)
def patch_memory_keychain(monkeypatch):
    """Inject deterministic key material for tests without env fallback."""
    monkeypatch.setattr("agent_host.memory.keychain._load_from_keychain", lambda: b"k" * 32)


def build_tool_executor(
    tmp_path: Path,
    *,
    search_scan_limit: int = 5000,
    event_bus=None,
):
    """Create a ToolExecutor with proper DI plugin construction.

    Shared helper for all test files that need a working executor.
    """
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.adapters.tools.files import FilesPlugin
    from agent_host.adapters.tools.browse_web import BrowseWebPlugin
    from agent_host.tools.executor import ToolExecutor

    plugins = [
        FilesPlugin(
            plan_store=InMemoryPlanStore(),
            allowed_roots=[tmp_path.resolve()],
            search_scan_limit=max(200, search_scan_limit),
        ),
        BrowseWebPlugin(),
    ]
    return ToolExecutor(plugins=plugins, event_bus=event_bus)


def apply_files_for_test(executor, arguments):
    """Exercise the real files approval boundary with an explicit fake owner click."""
    import asyncio
    from agent_host.contracts.types.tool_context import FileToolContext

    async def approve(_request):
        return "once"

    async def execute(args):
        return await asyncio.to_thread(executor.execute, "files", args)

    return asyncio.run(
        executor.get("files").execute_scoped(
            {"action": "apply", **arguments},
            ctx=FileToolContext(request_approval=approve, execute=execute),
        )
    )
