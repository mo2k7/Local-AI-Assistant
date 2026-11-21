"""Unified file tool. Mutations are added behind owner approval in B6."""

import asyncio
import os
import re
import threading
from contextvars import ContextVar
from dataclasses import dataclass

from jsonschema import Draft7Validator
import json
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools.files.find import FileFinder, Scanner
from agent_host.adapters.tools.files.changes import (
    CardValueTooLong,
    FileChanges,
    _card_value,
    _display,
)
from agent_host.adapters.tools._path_security import PathRefused, default_blocked_set, normalize_user_path
from agent_host.adapters.tools.files.info import file_info
from agent_host.adapters.tools.files.read import read_file
from agent_host.adapters.tools.files.read.archive import SENSITIVE_MEMBER_OK
from agent_host.adapters.tools.files.sensitive import sensitive_read
from agent_host.contracts.ports.access import (
    GENERAL_WORKSPACE_ID, current_workspace, folder_mode, held_edits, inside_any,
)
from agent_host.contracts.types.agent_environment import AccessMode
from agent_host.contracts.ports.spotlight import SpotlightPort
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.approval import ApprovalRequest, PermissionClass
from agent_host.contracts.types.errors import (
    AdapterError,
    AgentError,
    ErrorCode,
    ToolExecutionError,
)
from agent_host.contracts.types.tool_context import FileToolContext
from agent_host.contracts.types.receipts import UndoReason
from agent_host.contracts.types.result import Failure, Result, Success


# request_permission verbs (free text). Checked in this order: apply-gated, direct
# change, read. Anything else is unknown and gets an ordinary permission card.
_APPLY_GATED_VERBS = frozenset({
    "apply", "move", "delete", "trash", "remove", "organize", "organise", "overwrite",
    "replace", "sort", "tidy", "clean", "cleanup", "bulk", "erase", "wipe", "purge",
    "shred", "destroy", "unlink", "discard",
})
_DIRECT_CHANGE_VERBS = frozenset({
    "create", "make", "write", "rename", "copy", "duplicate", "undo", "save", "edit",
    "modify", "update", "add", "archive", "compress", "zip", "unzip", "extract",
})
# Exactly how `files` actions are gated (told to the model after request_permission).
_APPLY_NOTE = (
    "No permission card is needed now. Moves, deletion (always to the Trash), "
    "overwrites, folder renames/copies, copies over 256 MB and any multi-item change run "
    "only as `files` action=propose followed by action=apply; the owner approves the exact "
    "plan on the apply card when you call apply. Do not request permission for it again. "
    "create_folder, rename/copy of one file and undo run directly when called."
)
_DIRECT_NOTE = (
    "Allowed for this session: `files` create_folder, rename (one file), copy (one file, "
    "up to 256 MB) and undo now run when called, without another prompt. Moves, deletion "
    "and multi-item changes still need action=propose, then owner approval on action=apply."
)
_READ_NOTE = (
    "`files` find, read, info and propose never need permission; call them directly. "
    "propose changes nothing: the owner approves a plan only when you call apply."
)
_READ_VERBS = frozenset({
    "read", "find", "search", "list", "info", "view", "open", "inspect", "look", "locate",
    "show", "preview", "examine", "check", "get", "browse", "scan", "summarize",
    "summarise", "propose", "plan",
})
# Politeness and filler skipped when keying an unknown verb's grant, so
# "Please symlink" and "Please chmod" get separate grants.
_FILLER_WORDS = frozenset({
    "please", "pls", "kindly", "can", "could", "would", "will", "you", "u", "just", "go",
    "ahead", "now", "then", "the", "a", "an", "to", "and", "i", "we", "want", "need",
    "let", "me", "us", "it", "this", "that", "these", "those", "my", "for", "quickly",
})
_ALL_VERBS = _APPLY_GATED_VERBS | _DIRECT_CHANGE_VERBS | _READ_VERBS


def _verb_words(phrase: str) -> set[str]:
    """Lower-case words of a verb phrase, with simple -s/-ing/-ed forms folded."""
    words: set[str] = set()
    for word in re.findall(r"[a-z]+", phrase.casefold()):
        words.add(word)
        for suffix in ("ing", "ed", "es", "s"):
            if word.endswith(suffix) and len(word) > len(suffix) + 2:
                stem = word[: -len(suffix)]
                words.update({stem, stem + "e"})
                if len(stem) > 2 and stem[-1] == stem[-2]:
                    words.add(stem[:-1])  # "copying" ok; "dropped" -> "drop"
                if stem.endswith("i"):
                    words.add(stem[:-1] + "y")  # "copies" -> "copy"
    return words & _ALL_VERBS


_ACTIONS = frozenset({
    "find", "read", "info", "create_folder", "rename", "copy", "propose", "apply", "undo",
})


def _describe(exc: BaseException) -> str:
    if isinstance(exc, OSError) and exc.strerror:
        return f"{exc.strerror}: {exc.filename}" if exc.filename else exc.strerror
    return str(exc)


SENSITIVE_READ_REFUSAL = (
    "{path} may hold secrets (keys, tokens or credentials), so reading it needs the "
    "owner's approval on a card, which was not given. Don't retry unless the owner asks."
)


SENSITIVE_MEMBER_REFUSAL = (
    "The archive member {member} in {path} may hold secrets (keys, tokens or credentials), "
    "so reading it needs the owner's approval on a card, which was not given."
)


@dataclass
class _SensitiveMember:
    """Filled by ``execute`` (in the worker thread) when the archive reader refused a
    sensitive entry: the card is built from these fields, never from error text."""
    path: Path | None = None
    member: str | None = None


@dataclass(frozen=True)
class _ApprovalPermit:
    plan_id: str
    digest: str
    owner_auth: bool = False  # the card required (and so got) the owner's Touch ID
    protected_paths: frozenset[str] = frozenset()  # exactly what that card showed


_PATH_KEYS = frozenset({"path", "to", "src", "dest", "source", "destination", "target", "from",
                        "folder", "new_path"})


def _argument_paths(value: Any) -> list[str]:
    """Every path-like string in a files call's arguments (ops lists included)."""
    found: list[str] = []
    if isinstance(value, Mapping):
        for key, item in value.items():
            if key in _PATH_KEYS and isinstance(item, str) and item:
                found.append(item)
            elif isinstance(item, Mapping | list | tuple):
                found.extend(_argument_paths(item))
    elif isinstance(value, list | tuple):
        for item in value:
            found.extend(_argument_paths(item))
    return found


#: Phase E: actions that change disk (or plan a change); refused in a Read Only workspace.
_CHANGE_ACTIONS = frozenset({"create_folder", "rename", "copy", "undo", "propose", "apply"})
HELD_FILES_TEXT = ("A Best-of-N version changes files only in its own copy, with shell commands "
                   "in the agent's environment; the files tool can't change anything here. "
                   "Nothing was changed.")
READ_ONLY_FILES_TEXT = (
    "This workspace is Read Only: the owner allows only reading here, so nothing was changed. "
    "Ask the owner to switch it to Edit Approved Files or Full Access.")
OUTSIDE_PROJECT_FILES_TEXT = (
    "That is outside this project's folders, so nothing was read or changed: a project's agent "
    "reads only its own folders and changes only those that aren't Read Only. Ask the owner to "
    "add the folder to this project, or work on it from the chat it belongs to.")
_READ_ACTIONS = frozenset({"read", "info"})


@dataclass(frozen=True)
class _ProjectScope:
    """Slice B: what a project's run may read (all its folders) and change (its editable
    ones), as real paths inside the granted folders."""

    read: tuple[str, ...]
    write: tuple[str, ...]


class FilesPlugin:
    name = "files"
    description = "Find, read and safely organize files inside allowed folders."

    def __init__(
        self,
        *,
        allowed_roots: Sequence[Path],
        plan_store: Any,
        spotlight: SpotlightPort | None = None,
        scanner: Scanner | None = None,
        search_scan_limit: int = 20000,
        operation_journal: Any = None,
        home: Path | None = None,
        blocked: BlockedSet | None = None,
    ):
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self.allowed_roots = tuple(root.expanduser().resolve() for root in allowed_roots)
        self.home = (home if home is not None else Path.home()).expanduser().resolve()
        self.changes = FileChanges(
            self.allowed_roots, plan_store=plan_store, operation_journal=operation_journal,
            home=self.home, blocked=self._blocked, undo_access=self._undo_access,
        )
        self.trash_directory = self.changes.engine._trash_directory()
        self.changes.engine._trash_override = lambda: self.trash_directory
        self._permit: ContextVar[_ApprovalPermit | None] = ContextVar(
            "files_approval", default=None
        )
        self._revoked: ContextVar[threading.Event | None] = ContextVar(
            "files_execution_revoked", default=None
        )
        self.changes.engine._check_active = self._check_active
        self._validator = Draft7Validator(self.input_schema)
        self._read_permit: ContextVar[Path | None] = ContextVar(
            "files_sensitive_read", default=None
        )
        self._member_hold: ContextVar[_SensitiveMember | None] = ContextVar(
            "files_sensitive_member", default=None
        )
        self.finder = FileFinder(
            self.allowed_roots, spotlight=spotlight, scanner=scanner, scan_limit=search_scan_limit,
            home=self.home, blocked=self._blocked,
        )

    @property
    def input_schema(self) -> dict[str, Any]:
        return json.loads((Path(__file__).parents[4] / "schemas/files.json").read_text())

    def validate(self, arguments: Mapping[str, Any]) -> dict[str, Any]:
        public = {
            key: value
            for key, value in arguments.items()
            if key not in {"_request_id", "_tool_call_id"}
        }
        errors = sorted(self._validator.iter_errors(public), key=lambda e: str(e.path))
        if errors:
            location = ".".join(str(part) for part in errors[0].absolute_path)
            raise ToolExecutionError(f"{location}: {errors[0].message}", error_type="validation")
        return dict(arguments)

    @classmethod
    def permission_class(cls, request: Mapping[str, Any]) -> PermissionClass:
        """Classify a ``request_permission`` verb (free text, e.g. "Read the PDF").

        Read verbs need no card. Verbs that can only run through propose/apply defer
        to the exact-plan apply card (never asked twice). Direct changes share one
        ``files:change`` grant. Unknown verbs get an ordinary card of their own class.
        """
        phrase = str(request.get("action", ""))
        words = _verb_words(phrase)
        if words & _APPLY_GATED_VERBS:
            return PermissionClass("change", required=True, deferred=True, note=_APPLY_NOTE)
        if words & _DIRECT_CHANGE_VERBS:
            return PermissionClass("change", required=True, note=_DIRECT_NOTE)
        if words & _READ_VERBS:
            return PermissionClass("read", required=False, note=_READ_NOTE)
        # Unknown verbs: an ordinary card, and a grant for this verb only.
        words_in_order = [word for word in re.findall(r"[a-z]+", phrase.casefold())
                          if word not in _FILLER_WORDS]
        verb = words_in_order[0] if words_in_order else "unknown"
        return PermissionClass(f"other:{verb}", required=True)

    @staticmethod
    def circuit_key(arguments: Mapping[str, Any]) -> str:
        """Each action has its own breaker: a failing reader never disables find."""
        action = arguments.get("action")
        return f"files:{action}" if action in _ACTIONS else "files"

    def _change_paths(self, arguments: Mapping[str, Any]) -> list[str] | None:
        """Every path a change touches: its arguments, an apply's stored plan, an undo's
        record. None when an apply's plan or an undo's record can't be found (the caller
        refuses: fail closed)."""
        paths = _argument_paths(arguments)
        action = arguments.get("action")
        changes = getattr(self, "changes", None)
        if action == "apply":
            plan = changes.store.get_plan(str(arguments.get("plan_id"))) if changes else None
            if not isinstance(plan, Mapping):
                return None
            paths += _argument_paths(plan.get("ops", []))
        elif action == "undo":
            record = changes.undo.records.get(str(arguments.get("undo_token"))) if changes else None
            if record is None:
                return None
            paths += [str(record.path)] + ([str(record.original)] if record.original else [])
        return paths

    def _project_scope(self, workspace: str | None) -> _ProjectScope | None:
        """The folders of the project this run is bound to (any workspace but general that
        the owner set up); None: general, a workspace never set up, or no access store,
        which keep every granted folder. A project without folders gets none (fail closed)."""
        access = getattr(self, "access", None)
        if access is None or workspace is None or workspace == GENERAL_WORKSPACE_ID:
            return None
        if not access.configured(workspace):
            return None  # never set up: General's folders (and General's mode, via mode_for)
        mode = access.mode_for(workspace)
        if mode is None:
            return None
        granted = [str(root) for root in self.allowed_roots]
        read: list[str] = []
        write: list[str] = []
        for folder in access.folders_for(workspace):
            real = os.path.realpath(folder.path)
            if not inside_any(real, granted):
                continue
            read.append(real)
            if folder_mode(mode, read_only=folder.read_only) != AccessMode.READ_ONLY:
                write.append(real)
        return _ProjectScope(tuple(read), tuple(write))

    def _undo_access(self, workspace: str | None, paths: Sequence[str]) -> UndoReason | None:
        """Use the recorded workspace and today's editable folders for every reversal."""
        access = getattr(self, "access", None)
        if access is None:
            return "blocked" if workspace is not None else None
        if not getattr(access, "receipt_undo_policy_available", True):
            return "blocked"
        if workspace is not None and access.mode_for(workspace) == AccessMode.READ_ONLY:
            return "blocked"
        touched = [os.path.realpath(path) for path in paths]
        # Moving or removing an ancestor also moves the read-only folder it contains.
        read_only = access.read_only_folders()
        if any(inside_any(path, read_only) for path in touched) or any(
                inside_any(folder, touched) for folder in read_only):
            return "blocked"
        scope = self._project_scope(workspace)
        if scope is not None and any(not inside_any(path, list(scope.write)) for path in touched):
            return "outside_roots"
        return None

    def _check_project_scope(self, arguments: Mapping[str, Any]) -> None:
        """Refuses, before any card, a read outside the project's folders or a change
        outside its editable ones (every path a change touches, its plan's or undo
        record's included; one that can't be found refuses)."""
        scope = self._project_scope(current_workspace())
        action = arguments.get("action")
        if scope is None:
            return
        if action in _READ_ACTIONS:
            paths: list[str] | None = [str(arguments.get("path", ""))]
            allowed = scope.read
        elif action in _CHANGE_ACTIONS:
            paths = self._change_paths(arguments)
            allowed = scope.write
        else:
            return  # find is narrowed where it runs
        if paths is None or not paths or any(
                not inside_any(os.path.realpath(os.path.expanduser(path)), list(allowed))
                for path in paths):
            raise ToolExecutionError(OUTSIDE_PROJECT_FILES_TEXT, error_type="permission")

    def _check_active(self) -> None:
        revoked = self._revoked.get()
        if revoked is not None and revoked.is_set():
            raise ValueError("File operation was cancelled")

    async def execute_scoped(
        self, arguments: Mapping[str, Any], *, ctx: FileToolContext
    ) -> dict[str, Any]:
        """Ask on the original request task; execute through the injected ToolExecutor.

        Approval and execution lifetime are separate server-owned capabilities.
        asyncio.to_thread copies their context; every worker is revoked even when
        it outlives coroutine cancellation, including direct changes and undo.
        """
        validated = self.validate(arguments)
        # Session 3: a best-of-N variant changes files only in its own copy (shell in the VM).
        if arguments.get("action") in _CHANGE_ACTIONS and held_edits():
            raise ToolExecutionError(HELD_FILES_TEXT, error_type="permission")
        # Phase E: a Read Only workspace (the owner's explicit choice) changes nothing.
        access = getattr(self, "access", None)
        workspace = current_workspace()
        if arguments.get("action") in _CHANGE_ACTIONS and access is not None:
            if workspace is not None and access.mode_for(workspace) == AccessMode.READ_ONLY:
                raise ToolExecutionError(READ_ONLY_FILES_TEXT, error_type="permission")
            # Any run: never a change inside a Read Only workspace's folder (fail closed by path).
            folders = access.read_only_folders()
            touched = self._change_paths(arguments) if folders else []
            if folders and (touched is None or any(
                    inside_any(os.path.realpath(os.path.expanduser(p)), folders) for p in touched)):
                raise ToolExecutionError(READ_ONLY_FILES_TEXT, error_type="permission")
        # Slice B: a project's run stays in its own folders.
        self._check_project_scope(arguments)
        read_permit = None
        if arguments.get("action") == "read":
            read_permit = await self._approve_sensitive_read(arguments, ctx)
        permit = None
        if arguments.get("action") == "apply":
            plan_id = str(arguments["plan_id"])
            try:
                digest, request, shown = await asyncio.to_thread(
                    self.changes.review_with_paths, plan_id)
            except ValueError as exc:
                raise ToolExecutionError(str(exc), error_type="validation") from exc
            if ctx.request_approval is not None:
                decision = await ctx.request_approval(request)
                if decision == "once":
                    permit = _ApprovalPermit(plan_id, digest, request.requires_owner_auth, shown)
            if permit is None:
                raise ToolExecutionError(
                    "File changes denied: owner approval required", error_type="permission"
                )
        token = self._permit.set(permit)
        read_token = self._read_permit.set(read_permit)
        hold = _SensitiveMember()
        hold_token = self._member_hold.set(hold)
        revoked = threading.Event()
        lifetime_token = self._revoked.set(revoked)
        try:
            try:
                return await ctx.execute(validated)
            except ToolExecutionError as exc:
                # Ruling 81b (third addendum): the reader found that the archive entry
                # it resolved is sensitive. Ask on the card, then read it once more.
                if (arguments.get("action") != "read" or read_permit is not None
                        or hold.path is None or hold.member is None):
                    raise
                await self._approve_sensitive_member(hold.path, hold.member, ctx, str(exc))
                self._read_permit.set(hold.path)
                return await ctx.execute(validated)
        finally:
            self._member_hold.reset(hold_token)
            revoked.set()
            self._revoked.reset(lifetime_token)
            self._read_permit.reset(read_token)
            self._permit.reset(token)

    async def _approve_sensitive_member(
        self, path: Path, member: str, ctx: FileToolContext, refusal: str
    ) -> None:
        """Ruling 81b (third and fourth addenda): the card for a sensitive archive member,
        built from the structured fields the reader reported: the archive's resolved
        path and the member's name, each in full as quoted, escaped data (Ruling 81b, sixth
        addendum: never truncated; a value too long to show refuses before the card)."""
        decision = None
        if ctx.request_approval is not None:
            try:
                request = ApprovalRequest(
                    tool="files",
                    title="Read a sensitive file",
                    detail=_card_value(str(path)),
                    reasons=("reads sensitive file (keys, tokens or credentials)",
                             f"Archive member: {_card_value(member)}"),
                    risk="medium",
                    offers_always=False,
                    requires_owner_auth=False,
                )
            except CardValueTooLong as exc:
                raise ToolExecutionError(str(exc), error_type="validation") from exc
            decision = await ctx.request_approval(request)
        if decision != "once":
            raise ToolExecutionError(refusal, error_type="permission")

    def _read_is_sensitive(self, path: Path, arguments: Mapping[str, Any]) -> bool:
        """The file itself is in the sensitive-read table. (An archive member is judged
        by the reader, on the entry it actually resolves: Ruling 81b, third addendum.)"""
        del arguments
        return sensitive_read(path, self.home)

    async def _approve_sensitive_read(
        self, arguments: Mapping[str, Any], ctx: FileToolContext
    ) -> Path | None:
        """Ruling 81b: the shell's sensitive-read card before ``read`` of such a path.
        Returns the approved resolved path, None when no card is needed; raises when the
        owner doesn't approve (nothing is read)."""
        checked = normalize_user_path(
            str(arguments.get("path", "")), allowed_roots=self.allowed_roots, must_exist=True,
            blocked=self._blocked,
        )
        if isinstance(checked, Failure):
            return None  # execute reports the path error itself
        path = checked.value
        if not await asyncio.to_thread(self._read_is_sensitive, path, arguments):
            return None
        decision = None
        if ctx.request_approval is not None:
            try:
                request = ApprovalRequest(
                    tool="files",
                    title="Read a sensitive file",
                    detail=_card_value(str(path)),
                    reasons=("reads sensitive file (keys, tokens or credentials)",),
                    risk="medium",
                    offers_always=False,
                    requires_owner_auth=False,
                )
            except CardValueTooLong as exc:
                raise ToolExecutionError(str(exc), error_type="validation") from exc
            decision = await ctx.request_approval(request)
        if decision != "once":
            raise ToolExecutionError(
                SENSITIVE_READ_REFUSAL.format(path=_display(str(path))), error_type="permission"
            )
        return path

    def execute(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        try:
            self.validate(arguments)
            action = arguments.get("action")
            if action in {"create_folder", "rename", "copy", "undo", "propose", "apply"}:
                with self.changes.lock:
                    self._check_active()
                    if action == "propose":
                        return Success(self.changes.propose(arguments))
                    if action == "apply":
                        permit = self._permit.get()
                        matches = permit is not None and permit.plan_id == arguments["plan_id"]
                        return Success(self.changes.apply(
                            arguments,
                            approved_digest=permit.digest if permit and matches else None,
                            approved_owner_auth=bool(permit and matches and permit.owner_auth),
                            approved_paths=(permit.protected_paths if permit and matches
                                            else frozenset()),
                        ))
                    return Success(self.changes.direct(arguments))
            if arguments.get("action") == "find":
                if not str(arguments.get("query", "")).strip():
                    raise ValueError("find requires a non-empty query")
                scope = self._project_scope(current_workspace())
                return Success(asyncio.run(self.finder.find(
                    arguments, within=scope.read if scope is not None else None)))
            if arguments.get("action") in {"read", "info"}:
                checked = normalize_user_path(
                    str(arguments.get("path", "")),
                    allowed_roots=self.allowed_roots,
                    must_exist=True,
                    blocked=self._blocked,
                )
                if isinstance(checked, Failure):
                    return checked
                if (
                    arguments["action"] == "read"
                    and self._read_permit.get() != checked.value
                    and self._read_is_sensitive(checked.value, arguments)
                ):
                    # Ruling 81b: only a read the owner approved on its card returns content.
                    return Failure(AgentError(
                        ErrorCode.PERMISSION,
                        SENSITIVE_READ_REFUSAL.format(path=_display(str(checked.value))),
                        source="files",
                    ))
                if arguments["action"] == "info":
                    return Success(file_info(checked.value))
                maximum = arguments.get("max_chars", 40000)
                if (
                    isinstance(maximum, bool)
                    or not isinstance(maximum, int)
                    or not 1 <= maximum <= 200000
                ):
                    raise ValueError("max_chars must be between 1 and 200000")
                for field in ("page", "offset"):
                    value = arguments.get(field, 1 if field == "page" else 0)
                    if (
                        isinstance(value, bool)
                        or not isinstance(value, int)
                        or value < (1 if field == "page" else 0)
                    ):
                        raise ValueError(f"Invalid {field}")
                read_arguments = {
                    key: value
                    for key, value in arguments.items()
                    if key
                    in {"page", "sheet", "byte_range", "max_chars", "member", "offset", "encoding"}
                }
                if arguments.get("member") is not None:
                    read_arguments[SENSITIVE_MEMBER_OK] = self._read_permit.get() == checked.value
                content = read_file(checked.value, read_arguments)
                if isinstance(content.get("next"), dict):  # never echoed to the model
                    content["next"].pop(SENSITIVE_MEMBER_OK, None)
                if content.get("sensitive_member"):
                    hold = self._member_hold.get()
                    if hold is not None:
                        hold.path = checked.value
                        hold.member = str(content["sensitive_member"])
                    return Failure(AgentError(
                        ErrorCode.PERMISSION,
                        SENSITIVE_MEMBER_REFUSAL.format(
                            member=_display(str(content["sensitive_member"])),
                            path=_display(str(checked.value))),
                        source="files",
                    ))
                return Success({**content, "path": str(checked.value)})
            raise ValueError("Unsupported files action")
        except PathRefused as exc:
            return Failure(exc.error)
        except FileNotFoundError as exc:
            return Failure(AgentError(ErrorCode.NOT_FOUND, _describe(exc), source="files"))
        except PermissionError as exc:
            return Failure(AgentError(ErrorCode.PERMISSION, _describe(exc), source="files"))
        except (
            ValueError, LookupError, TypeError, FileExistsError, IsADirectoryError,
            NotADirectoryError,
        ) as exc:
            return Failure(AgentError(ErrorCode.VALIDATION, _describe(exc), source="files"))
        except (OSError, AdapterError) as exc:
            # Disk, Trash or worker failures: these (only) count toward the breaker.
            return Failure(
                AgentError(ErrorCode.DEPENDENCY, _describe(exc), source="files", retryable=True)
            )

    def health_check(self) -> Result[bool]:
        return Success(True)
