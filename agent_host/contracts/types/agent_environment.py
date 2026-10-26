"""Agent environment types: access modes, resource claims, governor samples, bridge tickets.

Ring 0: no imports from core or adapters. Design: docs/design/agent-environment/index.html.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum


class AccessMode(StrEnum):
    """The one access level for the whole app, chosen by the owner (never by the agent)."""

    READ_ONLY = "read_only"
    EDIT = "edit"
    FULL = "full"


class Capability(StrEnum):
    """What an action needs. The access policy maps (mode, capability) to a verdict."""

    VM_ANYTHING = "vm_anything"
    FOLDERS_READ = "folders_read"
    FOLDERS_WRITE = "folders_write"
    OUTSIDE_FOLDERS = "outside_folders"
    HOST_COMMAND = "host_command"
    HOST_ADMIN = "host_admin"
    NETWORK_DOWNLOAD = "network_download"
    NETWORK_UPLOAD = "network_upload"
    CREDENTIAL_USE = "credential_use"
    HOST_ACTION = "host_action"
    LOCAL_SERVICE = "local_service"
    SCREEN_READ = "screen_read"
    SCREEN_ACT = "screen_act"
    SCREEN_ANY_APP = "screen_any_app"


class Verdict(StrEnum):
    ALLOW = "allow"
    ASK = "ask"
    TOUCH_ID = "touch_id"
    REFUSE = "refuse"


class HarmGuard(StrEnum):
    """Serious-harm actions that ask for Touch ID in every mode, Full Access included."""

    PURCHASE = "purchase"
    SEND = "send"
    CREDENTIAL = "credential"


@dataclass(frozen=True)
class PolicyDecision:
    verdict: Verdict
    reason: str
    guard: HarmGuard | None = None


class ToolKind(StrEnum):
    """One timeline lane per kind; also the governor's cost class."""

    WEB = "web"
    SHELL = "shell"
    MAC = "mac"
    FILES = "files"
    COMPUTER_USE = "computer_use"
    MEMORY = "memory"
    OTHER = "other"


class ClaimKind(StrEnum):
    PATH = "path"
    HOST = "host"
    SCREEN = "screen"
    MEMORY = "memory"
    ENVIRONMENT = "environment"


class ClaimMode(StrEnum):
    READ = "read"
    WRITE = "write"


@dataclass(frozen=True)
class ResourceClaim:
    """A resource one tool call touches. Reads share; a write excludes overlapping claims."""

    kind: ClaimKind
    key: str
    mode: ClaimMode = ClaimMode.READ


@dataclass(frozen=True)
class ToolInvocation:
    """One tool call as the scheduler sees it.

    ``cost_key`` is the call's shape for learned costs (``"shell:npm run build"``);
    ``dedupe_key`` lets identical read-only calls in one batch run once.
    """

    call_id: str
    kind: ToolKind
    claims: tuple[ResourceClaim, ...] = ()
    cost_key: str = ""
    dedupe_key: str = ""
    owner: bool = False


class MemoryPressure(StrEnum):
    NORMAL = "normal"
    WARNING = "warning"
    CRITICAL = "critical"


@dataclass(frozen=True)
class ResourceSample:
    """One reading of the Mac's load, fed to the concurrency governor."""

    memory_pressure: MemoryPressure = MemoryPressure.NORMAL
    cpu_load: float = 0.0
    thermal_serious: bool = False
    low_power: bool = False


class BridgeRoute(StrEnum):
    """Where a ``mac`` call runs."""

    HIDDEN_MAC = "hidden_mac"
    HOST = "host"
    HOST_ROOT = "host_root"


@dataclass(frozen=True)
class BridgeTicket:
    """A one-time permit for one literal ``mac`` call the backend saw in the agent's command."""

    ticket_id: str
    run_id: str
    lane_id: str
    argv_digest: str
    expires_at: float
    epoch: int
    signature: str


@dataclass(frozen=True)
class PathFacts:
    """What the host saw at a path, resolved (symlinks followed) by the executor."""

    real_path: str
    inside_granted: bool
    symlink_in_path: bool
    executable: bool
    is_dir: bool
    is_bundle: bool = False


class OpenKind(StrEnum):
    """How ``mac open`` may act below Full Access. None of these launches code.

    - WEB_PAGE: the http(s) URL goes to the default browser as a URL, never a path.
    - VIEW_COPY: the executor re-checks the path at use, reads it through a descriptor
      opened with O_NOFOLLOW, copies it to an app-owned folder and shows that copy in a
      viewer, so a file swapped after the check is never the one opened.
    - REVEAL: the folder is selected in Finder; nothing in it is opened.
    """

    WEB_PAGE = "web_page"
    VIEW_COPY = "view_copy"
    REVEAL = "reveal"


@dataclass(frozen=True)
class OpenPlan:
    kind: OpenKind
    target: str


@dataclass(frozen=True)
class BridgeDecision:
    route: BridgeRoute | None
    decision: PolicyDecision
    open_plan: OpenPlan | None = None
