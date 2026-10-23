"""Pytest configuration and shared fixtures."""
from __future__ import annotations

import hashlib
import os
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
    message = (
        "TEST ISOLATION BREACH: the suite modified tracked security files: "
        + ", ".join(changed)
    )
    reporter = session.config.pluginmanager.get_plugin("terminalreporter")
    if reporter is not None:
        reporter.write_line(message, red=True, bold=True)
    else:  # pragma: no cover
        print(message, file=sys.stderr)
    session.exitstatus = pytest.ExitCode.TESTS_FAILED



@pytest.fixture(autouse=True)
def isolate_writable_state(monkeypatch: pytest.MonkeyPatch, tmp_path_factory) -> Path:
    """Block .env loading and point every writable store at a throwaway dir.

    Uses ``tmp_path_factory`` rather than ``tmp_path`` so the isolation dirs do
    not show up inside the per-test ``tmp_path`` that many tests use as a
    search root or allowed root.
    """
    for name in [n for n in os.environ if _is_scrubbed_env_name(n)]:
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("PYTHON_DOTENV_DISABLED", "1")

    state_dir = tmp_path_factory.mktemp("isolated-state")
    monkeypatch.setenv(
        "AI_AGENT_UNIFIED_PLANNING_HASH_PIN_STORE",
        str(state_dir / "security" / "unified_planning_hash_store.json"),
    )
    monkeypatch.setenv("AI_AGENT_MEMORY_ROOT", str(state_dir / "memory"))
    monkeypatch.setenv("AI_AGENT_AUDIT_LOG_PATH", str(state_dir / "audit" / "audit.log"))
    monkeypatch.setenv("AI_AGENT_IMAGE_OUTPUT_ROOT", str(state_dir / "images"))
    monkeypatch.setenv("AI_AGENT_ARTIFACT_DIR", str(state_dir / "artifacts"))

    # Second guard: neuter the already-imported ``load_dotenv`` reference in
    # main.py even if PYTHON_DOTENV_DISABLED were ignored by a future dotenv.
    main_module = sys.modules.get("agent_host.main")
    if main_module is not None and hasattr(main_module, "load_dotenv"):
        monkeypatch.setattr(main_module, "load_dotenv", lambda *_a, **_k: False)
    return state_dir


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


class FakeUnifiedPlanner:
    """Deterministic planner stub used in tests.

    Replaces the real UnifiedPlanningEngine so tests don't need the
    ``unified-planning`` package installed.
    """

    version = "test-stub"
    policy_checksum = "test-policy-checksum"
    policy_attestation_verified = True
    package_hash = "test-package-hash"
    package_hash_verified = True
    package_hash_pinned = False
    package_hash_auto_rotate_enabled = False

    def analyze_complexity(self, *, steps, dependency_count):
        op_count = len(steps) if isinstance(steps, list) else 0
        score = op_count + int(dependency_count)
        if score <= 3:
            level = "low"
            strategy = "linear"
        elif score <= 8:
            level = "medium"
            strategy = "dependency_ordered"
        else:
            level = "high"
            strategy = "risk_first_structured"
        return {
            "score": score,
            "level": level,
            "strategy": strategy,
            "factors": {
                "op_count": op_count,
                "destructive_op_count": 0,
                "invalid_op_count": 0,
                "dependency_count": int(dependency_count),
            },
        }

    def plan_order(self, *, step_count, dependencies):
        _ = dependencies
        return {
            "engine": "unified-planning",
            "engine_version": self.version,
            "engine_name": "test-stub",
            "status": "SOLVED_SATISFICING",
            "ordered_indices": list(range(int(step_count))),
        }


@pytest.fixture(autouse=True)
def patch_secure_planner(monkeypatch):
    """Use a deterministic local planner stub in tests.

    Production still requires unified-planning; this patch is test-only to avoid
    external dependency installation in constrained CI/sandbox environments.

    Since ToolExecutor now receives plugins via DI (no internal
    ``_build_planner_engine``), this fixture patches the
    ``UnifiedPlanningEngine`` class itself so any code that instantiates
    it (including test helpers that build plugins) gets the fake.
    """
    monkeypatch.setattr(
        "agent_host.planning.UnifiedPlanningEngine",
        FakeUnifiedPlanner,
    )


def build_tool_executor(
    tmp_path: Path,
    *,
    enable_open_item: bool = False,
    search_scan_limit: int = 5000,
    event_bus=None,
):
    """Create a ToolExecutor with proper DI plugin construction.

    Shared helper for all test files that need a working executor.
    """
    from agent_host.adapters.tools.create_directory import CreateDirectoryPlugin
    from agent_host.adapters.tools.open_item import OpenItemPlugin
    from agent_host.adapters.tools.read_document import ReadDocumentPlugin
    from agent_host.adapters.tools.planner import PlannerPlugin
    from agent_host.adapters.tools.plan_ops import PlanOpsPlugin
    from agent_host.adapters.tools.apply_ops import ApplyOpsPlugin
    from agent_host.adapters.tools.browse_web import BrowseWebPlugin
    from agent_host.adapters.tools.search_files import SearchFilesPlugin
    from agent_host.adapters.storage.in_memory_plan_store import InMemoryPlanStore
    from agent_host.tools.executor import ToolExecutor

    planner_engine = FakeUnifiedPlanner()
    plan_store = InMemoryPlanStore()
    roots_list = [tmp_path.resolve()]

    plugins = [
        CreateDirectoryPlugin(allowed_roots=roots_list),
        OpenItemPlugin(allowed_roots=roots_list, enable=enable_open_item),
        ReadDocumentPlugin(allowed_roots=roots_list),
        PlannerPlugin(planner_engine=planner_engine, plan_store=plan_store, allowed_roots=roots_list),
        PlanOpsPlugin(planner_engine=planner_engine, plan_store=plan_store, allowed_roots=roots_list),
        ApplyOpsPlugin(plan_store=plan_store, allowed_roots=roots_list, enable_open_item=enable_open_item),
        BrowseWebPlugin(),
        SearchFilesPlugin(allowed_roots=roots_list, search_scan_limit=max(200, search_scan_limit)),
    ]

    return ToolExecutor(plugins=plugins, event_bus=event_bus)
