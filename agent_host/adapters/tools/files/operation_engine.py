"""Tool plugin: files.

Executes a previously-created plan (from ``PlanOpsPlugin``) by applying
file operations (move, rename, copy, delete) with conflict resolution,
trash-based deletion, verification, and idempotency support.

Reads plans from the shared ``InMemoryPlanStore`` and performs real
filesystem mutations.
"""

from __future__ import annotations

import ctypes
import errno
import json
import logging
import os
import shutil
import secrets
import stat
import uuid
from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence

from agent_host.adapters.tools._path_security import (
    PathRefused, blocked_failure, default_blocked_set, normalize_user_path,
)
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.adapters.tools.files.io import open_directory, open_regular
from agent_host.adapters.tools.files.undo import verify_full
from agent_host.contracts.types.receipts import UndoFingerprint
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success

logger = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants (mirrored from ToolExecutor)
# ---------------------------------------------------------------------------
_OVERWRITE_POLICIES = {"fail", "rename", "overwrite"}
_TRASH_COLLISION_ATTEMPTS = 100
_APPLY_IDEMPOTENCY_CACHE_MAX = 200


# ---------------------------------------------------------------------------
# Plugin
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class _UndoContext:
    task_id: str
    op_id: str
    fingerprint: UndoFingerprint | None
    before_commit: Callable[[], None] | None


class FileOperationEngine:
    """Self-contained plugin for the ``files`` tool.

    Executes an ordered plan of file operations stored in the shared
    plan store.  Supports dry-run mode, stop-on-error, post-op
    verification, and idempotency keys.
    """

    def __init__(
        self,
        *,
        plan_store: Any,
        allowed_roots: Sequence[Path],
        operation_journal: Any | None = None,
        blocked: BlockedSet | None = None,
    ) -> None:
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self._plan_store = plan_store
        self._allowed_roots: list[Path] = [
            r.expanduser().resolve(strict=False) for r in allowed_roots
        ]
        self._idempotency_cache: dict[str, dict] = {}
        self._operation_journal = operation_journal
        self._undo_origin: ContextVar[_UndoContext | None] = (
            ContextVar("undo_origin", default=None)
        )
        self._trash_override: Callable[[], Path] | None = None
        self._check_active: Callable[[], None] | None = None
        # Ruling 81a (third addendum): called right before every mutation with
        # (op kind, source, destination actually written, overwrite?); raises
        # _GuardStop to refuse the op and every later op.
        self._write_guard: Callable[[str, Path, Path | None, bool], None] | None = None
        # Ruling 83d: called for every entry inside a tree a copy writes (before it is
        # written) or a move renames (right after, then undone on a stop) with (op kind,
        # the entry's kernel path, where a move took it from, its path relative to the
        # op's top folder, is it a folder?); raises _GuardStop like _write_guard.
        self._entry_guard: Callable[[str, Path, Path | None, Path, bool], None] | None = None
        # Phase 2 §6.3.2 (subset): told about every change right after it lands (the
        # journal's after_mutation / after_overwrite_cleanup events), so an approved plan's
        # ops can be undone later. Never sees file content.
        self._op_observer: Callable[[Mapping[str, Any]], None] | None = None

    # ------------------------------------------------------------------
    # ToolPlugin protocol
    # ------------------------------------------------------------------

    @property
    def name(self) -> str:
        return "files"

    @property
    def description(self) -> str:
        return (
            "Execute a previously-created file operation plan with "
            "conflict resolution and verification"
        )

    @property
    def input_schema(self) -> dict[str, Any]:
        return {
            "type": "object",
            "properties": {
                "plan_id": {
                    "type": "string",
                    "description": "The plan ID returned by files action=propose",
                },
                "dry_run": {
                    "type": "boolean",
                    "description": (
                        "If true, preview what would happen without executing any operations"
                    ),
                },
                "stop_on_error": {
                    "type": "boolean",
                    "description": (
                        "If true, stop processing remaining ops after the first failure"
                    ),
                },
                "verify_after": {
                    "type": "boolean",
                    "description": (
                        "If true (default), verify each operation completed successfully"
                    ),
                },
                "idempotency_key": {
                    "type": "string",
                    "description": (
                        "Optional key for idempotent replay. If the same "
                        "key is submitted again, the cached result is returned."
                    ),
                },
            },
            "required": ["plan_id"],
        }

    def execute(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        """Execute the files tool, returning Success or Failure."""
        try:
            return self._execute_inner(arguments)
        except PathRefused as exc:
            return Failure(exc.error)
        except Exception as exc:
            return Failure(
                AgentError(
                    code=ErrorCode.INTERNAL,
                    message=f"Unexpected error in files: {exc}",
                    source="files",
                )
            )

    def health_check(self) -> Result[bool]:
        return Success(True)

    @contextmanager
    def recording_undo(self, task_id: str, op_id: str,
                       fingerprint: UndoFingerprint | None = None,
                       before_commit: Callable[[], None] | None = None) -> Iterator[None]:
        """Mark reversals so receipt recovery never treats one as a new change."""
        if _RENAMEATX_NP is None:
            raise OSError(errno.ENOTSUP, "Undo requires atomic, no-replace rename support")
        token = self._undo_origin.set(_UndoContext(task_id, op_id, fingerprint, before_commit))
        try:
            yield
        finally:
            self._undo_origin.reset(token)

    def _journal(self, event: Mapping[str, Any]) -> None:
        check = getattr(self, "_check_active", None)
        if str(event.get("phase", "")).startswith("before") and check is not None:
            check()
        origin = self._undo_origin.get()
        if origin is not None:
            event = {**event, "undo_of_task_id": origin.task_id, "op_id": origin.op_id}
        observer = self._op_observer
        if origin is None and observer is not None and event.get("phase") in ("after_mutation", "after_overwrite_cleanup"):
            observer(event)
        if self._operation_journal is None:
            return
        if "landed_identity" in event:
            event = {key: value for key, value in event.items() if key != "landed_identity"}
        try:
            self._operation_journal.record({"tool": "files", **dict(event)})
        except Exception:
            if origin is None or event.get("phase") != "after_mutation":
                raise
            # The verified rename already landed. Persist its true outcome in the
            # receipt even if the separate post-mutation operation log is unavailable.
            logger.warning("Could not journal a completed file undo")

    # ------------------------------------------------------------------
    # Internal — trash helpers
    # ------------------------------------------------------------------

    @staticmethod
    def _trash_directory() -> Path:
        return Path.home().expanduser().resolve(strict=False) / ".Trash"

    def _trash_directory_candidates(self, *, src_path: Path) -> list[Path]:
        candidates: list[Path] = [
            self._trash_override() if self._trash_override else self._trash_directory()
        ]
        src_resolved = src_path.expanduser().resolve(strict=False)
        for root in self._allowed_roots:
            if src_resolved == root or root in src_resolved.parents:
                candidate = root / ".ai-agent-trash"
                if candidate not in candidates:
                    candidates.append(candidate)
                break
        return candidates

    @staticmethod
    def _next_available_trash_path(name: str, *, trash_dir: Path) -> Path:
        preferred = trash_dir / name
        if not preferred.exists():
            return preferred

        source = Path(name)
        suffix = "".join(source.suffixes)
        stem = source.name[: -len(suffix)] if suffix else source.name
        stem = stem.rstrip() or "item"

        for index in range(1, _TRASH_COLLISION_ATTEMPTS + 1):
            candidate = trash_dir / f"{stem} {index}{suffix}"
            if not candidate.exists():
                return candidate

        return trash_dir / f"{stem}-{uuid.uuid4().hex}{suffix}"

    def _trash_for_undo(self, current: Path, *, expect_identity: tuple[int, int]) -> Path:
        """Trash only the checked item, using its current unapproved deletion rights."""
        self._guard("delete", current, None, False)
        self._journal({"phase": "before_mutation", "op": "undo", "path": str(current)})
        destination = self._move_path_to_trash(current, expect_identity=expect_identity)
        self._journal({"phase": "after_mutation", "op": "undo", "path": str(current),
                       "trashed_to": str(destination)})
        return destination

    def _trash_checked_at(self, source: int, name: str, trash: int,
                          expect_identity: tuple[int, int]) -> Path:
        origin = _fd_path(source) / name
        self._guard("delete", origin, None, False)
        if _fd_path(source) == _fd_path(trash):
            raise FileChangedError(f"{origin} is already in the Trash")

        def check_entry(written: Path, removed: Path | None, relative: Path,
                        directory: bool) -> None:
            self._check_blocked(written)
            if self._entry_guard is not None:
                # Judge each entry at its original location, where undo removes it.
                self._entry_guard("delete", written, None, relative, directory)

        # A verified undo never copies then unlinks. If this Trash is on a different
        # volume the rename returns EXDEV, leaving the source for the root-local Trash.
        _require_identity(source, name, expect_identity)
        trash_directory = _fd_path(trash)
        staged = _STAGING_PREFIX + secrets.token_hex(16)
        _rename_excl(source, name, trash, staged)
        try:
            _require_identity(trash, staged, expect_identity)
            _judge_staged(trash, staged, origin, origin, check_entry)
            if _fd_path(source) != origin.parent or _fd_path(trash) != trash_directory:
                raise FileChangedError("A checked folder moved during undo")
            context = self._undo_origin.get()
            _require_identity(trash, staged, expect_identity, context.fingerprint if context else None)
            destination, _ = self._land_in_trash(
                trash, staged, trash, name, before_commit=context.before_commit if context else None)
            return destination
        except Exception:
            try:
                _undo_staging(trash, staged, source, name)
            except OSError as exc:
                raise _OpError(f"Could not restore {origin}; the item is at "
                               f"{_fd_path(trash) / staged}") from exc
            raise

    def _land_in_trash(self, source: int, entry: str, trash: int, name: str, *,
                       before_commit: Callable[[], None] | None = None) -> tuple[Path, tuple[int, int]]:
        for attempt in range(_TRASH_COLLISION_ATTEMPTS + 1):
            final = name if attempt == 0 else f"{name}-{uuid.uuid4().hex}"
            destination = _fd_path(trash) / final
            self._check_blocked(destination)
            if before_commit is not None:
                before_commit()
            try:
                identity = _identity(os.stat(entry, dir_fd=source, follow_symlinks=False))
                _rename_excl(source, entry, trash, final)
                return destination, identity
            except FileExistsError:
                continue
        raise FileExistsError("Trash has too many filename collisions")

    def _move_path_to_trash(self, src_path: Path, *,
                            expect_identity: tuple[int, int] | None = None) -> Path:
        destination, _ = self._trash_with_identity(src_path, expect_identity=expect_identity)
        return destination

    def _trash_with_identity(self, src_path: Path, *,
                             expect_identity: tuple[int, int] | None = None
                             ) -> tuple[Path, tuple[int, int] | None]:
        """Move a path to trash, trying candidates in order.

        Returns the final trash path on success.
        Raises ``OSError`` if all candidates fail.
        """
        self._check_blocked_tree(src_path)
        move_errors: list[OSError] = []

        for trash_dir in self._trash_directory_candidates(src_path=src_path):
            parent = trash = source = -1
            try:
                # H3: create just the private Trash entry under a held safe parent.
                # A symlinked Trash is never resolved or used, even as a fallback.
                self._check_blocked(trash_dir)
                parent = _open_dir(trash_dir.parent)
                try:
                    os.mkdir(trash_dir.name, 0o700, dir_fd=parent)
                except FileExistsError:
                    pass
                status = os.stat(trash_dir.name, dir_fd=parent, follow_symlinks=False)
                if not stat.S_ISDIR(status.st_mode) or status.st_uid != os.getuid():
                    raise PermissionError("Trash must be a real directory owned by this user")
                trash = _open_dir(trash_dir.name, parent)
                source = _open_dir(src_path.parent)
                kernel_source = _fd_path(source) / src_path.name
                self._check_blocked_tree(kernel_source)
                if expect_identity is not None:
                    return self._trash_checked_at(source, src_path.name, trash, expect_identity), expect_identity
                if _fd_path(source) == _fd_path(trash):
                    return kernel_source, None
                # Exclusive rename is atomic and never overwrites a collision or
                # copies then unlinks owner data. EXDEV tries the root-local Trash.
                return self._land_in_trash(source, src_path.name, trash, src_path.name)
            except (OSError, _GuardStop) as exc:
                if expect_identity is not None and isinstance(exc, OSError) and exc.errno == errno.ETIMEDOUT:
                    raise
                if isinstance(exc, _GuardStop):
                    if expect_identity is not None and source >= 0:
                        raise  # Source policy refusals apply to every Trash candidate.
                    exc = OSError(str(exc))
                move_errors.append(exc)
                continue
            finally:
                for descriptor in (source, trash, parent):
                    if descriptor >= 0:
                        os.close(descriptor)

        if move_errors:
            raise move_errors[-1]
        raise OSError("No writable trash directory available")

    # ------------------------------------------------------------------
    # Internal — destination resolution
    # ------------------------------------------------------------------

    @staticmethod
    def _next_available_destination_path(destination: Path) -> Path:
        if not destination.exists():
            return destination

        suffix = "".join(destination.suffixes)
        stem = destination.name[: -len(suffix)] if suffix else destination.name
        stem = stem.rstrip() or "item"
        for index in range(1, 1001):
            candidate = destination.parent / f"{stem} {index}{suffix}"
            if not candidate.exists():
                return candidate
        return destination.parent / f"{stem}-{uuid.uuid4().hex}{suffix}"

    def _resolve_destination_with_policy(
        self,
        *,
        destination: Path,
        overwrite_policy: str,
    ) -> tuple[Path, bool]:
        """Resolve destination path according to conflict policy.

        Returns ``(resolved_destination, destination_already_exists)``.
        Raises ``ValueError`` on fail-policy conflict.
        """
        destination_exists = destination.exists()
        if not destination_exists:
            return destination, False

        if overwrite_policy == "rename":
            return self._next_available_destination_path(destination), True
        if overwrite_policy == "overwrite":
            return destination, True
        raise ValueError(f"Destination already exists: {destination} (overwrite_policy=fail)")

    # ------------------------------------------------------------------
    # Internal — post-op verification
    # ------------------------------------------------------------------

    @staticmethod
    def _verify_apply_result(
        *,
        op_kind: str,
        src_path: Path,
        dest_path: Path | None,
    ) -> str | None:
        """Verify an operation completed successfully.

        Returns ``None`` on success or an error message string.
        """
        if op_kind in {"move", "rename"}:
            if dest_path is None:
                return "Verification failed: destination path missing"
            if src_path.exists():
                return f"Verification failed: source still exists after {op_kind}: {src_path}"
            if not dest_path.exists():
                return f"Verification failed: destination missing after {op_kind}: {dest_path}"
            return None
        if op_kind == "copy":
            if dest_path is None:
                return "Verification failed: destination path missing"
            if not src_path.exists():
                return f"Verification failed: source missing after copy: {src_path}"
            if not dest_path.exists():
                return f"Verification failed: destination missing after copy: {dest_path}"
            return None
        if op_kind == "delete":
            if src_path.exists():
                return f"Verification failed: source still exists after delete: {src_path}"
            return None
        return None

    # ------------------------------------------------------------------
    # Internal — env var helper
    # ------------------------------------------------------------------

    @staticmethod
    def _is_enabled_env_var(name: str) -> bool:
        raw = os.getenv(name)
        if raw is None:
            return False
        return raw.strip().lower() in {"1", "true", "yes", "on"}

    # ------------------------------------------------------------------
    # Internal — main execution
    # ------------------------------------------------------------------

    def _execute_inner(  # noqa: C901 — faithful reproduction of files logic
        self,
        arguments: Mapping[str, Any],
    ) -> Result[dict[str, Any]]:
        plan_id = str(arguments.get("plan_id", "")).strip()
        if not plan_id:
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files requires 'plan_id'",
                    source="files",
                )
            )

        # Prune expired plans, then look up.
        self._plan_store.prune_expired()
        plan = self._plan_store.get_plan(plan_id)
        if plan is None:
            return Failure(
                AgentError(
                    code=ErrorCode.NOT_FOUND,
                    message=f"Unknown or expired plan_id: {plan_id}",
                    source="files",
                )
            )

        # ----- Parse boolean flags -----
        dry_run_raw = arguments.get("dry_run", False)
        if not isinstance(dry_run_raw, bool):
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files 'dry_run' must be a boolean when provided",
                    source="files",
                )
            )
        dry_run: bool = dry_run_raw

        stop_on_error_raw = arguments.get("stop_on_error", False)
        if not isinstance(stop_on_error_raw, bool):
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files 'stop_on_error' must be a boolean when provided",
                    source="files",
                )
            )
        stop_on_error: bool = stop_on_error_raw

        verify_after_raw = arguments.get("verify_after", True)
        if not isinstance(verify_after_raw, bool):
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files 'verify_after' must be a boolean when provided",
                    source="files",
                )
            )
        verify_after: bool = verify_after_raw

        # ----- Idempotency key -----
        idempotency_key_raw = arguments.get("idempotency_key")
        if idempotency_key_raw is None:
            idempotency_key = ""
        elif isinstance(idempotency_key_raw, str):
            idempotency_key = idempotency_key_raw.strip()
            if not idempotency_key:
                return Failure(
                    AgentError(
                        code=ErrorCode.VALIDATION,
                        message="files 'idempotency_key' cannot be empty",
                        source="files",
                    )
                )
        else:
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files 'idempotency_key' must be a string when provided",
                    source="files",
                )
            )

        # Check idempotency cache.
        if idempotency_key and idempotency_key in self._idempotency_cache:
            cached = self._idempotency_cache[idempotency_key]
            replay = json.loads(json.dumps(cached))
            replay["idempotency_key"] = idempotency_key
            replay["idempotent_replay"] = True
            return Success(replay)

        # ----- Execute ops -----
        ops = plan.get("ops", [])
        if not isinstance(ops, list):
            return Failure(
                AgentError(
                    code=ErrorCode.INTERNAL,
                    message=f"Invalid plan data for {plan_id}",
                    source="files",
                )
            )

        results: list[dict[str, Any]] = []
        failures = 0
        applied = 0
        skipped = 0
        stop_processing = False
        stop_reason = "Skipped because stop_on_error=true after prior failure"
        hard_delete_enabled = False

        for index, op in enumerate(ops):
            operation_index = index
            if isinstance(op, Mapping):
                raw_source_index = op.get("source_index")
                if isinstance(raw_source_index, int) and raw_source_index >= 0:
                    operation_index = raw_source_index

            # Skip remaining ops after a prior failure when stop_on_error.
            if stop_processing:
                skipped += 1
                results.append(
                    {
                        "index": operation_index,
                        "ok": False,
                        "skipped": True,
                        "error": stop_reason,
                    }
                )
                continue

            if not isinstance(op, Mapping):
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "ok": False,
                        "error": "Invalid op record",
                    }
                )
                if stop_on_error:
                    stop_processing = True
                continue

            if op.get("issues"):
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op.get("op"),
                        "ok": False,
                        "error": "; ".join(str(issue) for issue in op.get("issues", [])),
                    }
                )
                if stop_on_error:
                    stop_processing = True
                continue

            op_kind = str(op.get("op", ""))
            src_raw = str(op.get("src", ""))
            dest_raw = op.get("dest")
            overwrite_policy_raw = str(op.get("overwrite_policy", "fail")).strip().lower()

            if overwrite_policy_raw not in _OVERWRITE_POLICIES:
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op_kind,
                        "ok": False,
                        "src": src_raw,
                        "dest": (str(dest_raw) if isinstance(dest_raw, str) else None),
                        "error": (
                            f"Invalid overwrite_policy: {overwrite_policy_raw} "
                            f"(expected one of: "
                            f"{', '.join(sorted(_OVERWRITE_POLICIES))})"
                        ),
                    }
                )
                if stop_on_error:
                    stop_processing = True
                continue

            # Re-validate paths at execution time (TOCTOU mitigation).
            is_link_op = op_kind in ("delete", "move")
            src_path_result = normalize_user_path(
                src_raw,
                allowed_roots=self._allowed_roots,
                must_exist=False,
                operate_on_symlink_path=is_link_op,
                check_target_root=not is_link_op,
                blocked=self._blocked,
            )
            if isinstance(src_path_result, Failure):
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op_kind,
                        "ok": False,
                        "src": src_raw,
                        "error": src_path_result.error.message,
                    }
                )
                if stop_on_error:
                    stop_processing = True
                continue
            src_path: Path = src_path_result.unwrap()

            dest_path: Path | None = None
            if isinstance(dest_raw, str) and dest_raw:
                dest_path_result = normalize_user_path(
                    dest_raw,
                    allowed_roots=self._allowed_roots,
                    must_exist=False,
                    blocked=self._blocked,
                )
                if isinstance(dest_path_result, Failure):
                    failures += 1
                    results.append(
                        {
                            "index": operation_index,
                            "op": op_kind,
                            "ok": False,
                            "src": str(src_path),
                            "dest": dest_raw,
                            "error": dest_path_result.error.message,
                        }
                    )
                    if stop_on_error:
                        stop_processing = True
                    continue
                dest_path = dest_path_result.unwrap()

            try:
                if op_kind in {"move", "rename"}:
                    self._apply_move_rename(
                        op_kind=op_kind,
                        src_path=src_path,
                        dest_path=dest_path,
                        overwrite_policy_raw=overwrite_policy_raw,
                        dry_run=dry_run,
                        verify_after=verify_after,
                        operation_index=operation_index,
                        results=results,
                    )
                    if not dry_run:
                        applied += 1

                elif op_kind == "copy":
                    self._apply_copy(
                        src_path=src_path,
                        dest_path=dest_path,
                        overwrite_policy_raw=overwrite_policy_raw,
                        dry_run=dry_run,
                        verify_after=verify_after,
                        operation_index=operation_index,
                        results=results,
                    )
                    if not dry_run:
                        applied += 1

                elif op_kind == "delete":
                    delete_ok = self._apply_delete(
                        src_path=src_path,
                        hard_delete_enabled=hard_delete_enabled,
                        dry_run=dry_run,
                        verify_after=verify_after,
                        operation_index=operation_index,
                        stop_on_error=stop_on_error,
                        results=results,
                    )
                    if delete_ok is None:
                        # Trash failure was handled inside _apply_delete.
                        failures += 1
                        if stop_on_error:
                            stop_processing = True
                        continue
                    if not dry_run:
                        applied += 1

                else:
                    raise _OpError(f"Unsupported operation kind: {op_kind}")

            except (_GuardStop, PathRefused) as stop_exc:
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op_kind,
                        "ok": False,
                        "stopped": True,
                        "src": str(src_path),
                        "dest": str(dest_path) if dest_path else None,
                        "error": str(stop_exc),
                        "error_type": "permission",
                        "retryable": False,
                    }
                )
                stop_processing = True
                stop_reason = (
                    f"Skipped: the plan stopped at op {operation_index} ({stop_exc})"
                )

            except _OpError as op_exc:
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op_kind,
                        "ok": False,
                        "src": str(src_path),
                        "dest": str(dest_path) if dest_path else None,
                        "error": str(op_exc),
                        "error_type": op_exc.error_type,
                        "retryable": op_exc.retryable,
                    }
                )
                if stop_on_error:
                    stop_processing = True

            except Exception as exc:
                failures += 1
                results.append(
                    {
                        "index": operation_index,
                        "op": op_kind,
                        "ok": False,
                        "src": str(src_path),
                        "dest": str(dest_path) if dest_path else None,
                        "error": str(exc),
                    }
                )
                if stop_on_error:
                    stop_processing = True

        # ----- Build result payload -----
        result_payload: dict[str, Any] = {
            "ok": failures == 0,
            "plan_id": plan_id,
            "dry_run": dry_run,
            "stop_on_error": stop_on_error,
            "verify_after": verify_after,
            "idempotency_key": idempotency_key or None,
            "idempotent_replay": False,
            "applied": (applied if not dry_run else len([row for row in results if row.get("ok")])),
            "failed": failures,
            "skipped": skipped,
            "results": results,
        }

        # Store idempotency cache entry.
        if idempotency_key:
            while (
                len(self._idempotency_cache) >= _APPLY_IDEMPOTENCY_CACHE_MAX
                and idempotency_key not in self._idempotency_cache
            ):
                oldest_key = next(iter(self._idempotency_cache))
                self._idempotency_cache.pop(oldest_key, None)
            self._idempotency_cache[idempotency_key] = json.loads(json.dumps(result_payload))

        return Success(result_payload)

    # ------------------------------------------------------------------
    # Per-op execution helpers
    # ------------------------------------------------------------------

    def _guard(self, op_kind: str, src: Path, dest: Path | None, overwrite: bool) -> None:
        self._check_blocked_tree(src)
        if dest is not None:
            self._check_blocked(dest)
            if overwrite:
                self._check_blocked_tree(dest)
        if self._write_guard is not None:
            self._write_guard(op_kind, src, dest, overwrite)

    def _check_blocked(self, path: Path) -> None:
        lexical = Path(os.path.normpath(path))
        hit = self._blocked.match(str(lexical))
        if hit is None:
            hit = self._blocked.match(str(path.resolve(strict=False)))
        if hit is not None:
            raise PathRefused(blocked_failure(lexical, hit).error)

    def _check_blocked_key(self, path: Path) -> None:
        """Deny-side probe of a canonical entry; full resolution stays at I/O boundaries."""
        if hit := self._blocked.match(str(path)):
            raise PathRefused(blocked_failure(path, hit).error)

    def _check_blocked_tree(self, path: Path) -> None:
        """Refuse an ancestor operation before inspecting any denied descendant."""
        self._check_blocked(path)
        try:
            status = path.lstat()
        except FileNotFoundError:
            return
        if not stat.S_ISDIR(status.st_mode):
            return
        top = _open_dir(path)
        try:
            count = 0
            for _current, directories, names, directory in os.fwalk(".", dir_fd=top):
                current = _fd_path(directory)
                self._check_blocked(current)
                # The directory fd already proves every parent. Resolve only links;
                # resolving every ordinary child repeats a full parent walk per entry.
                with os.scandir(directory) as listing:
                    for entry in listing:
                        count += 1
                        if count > _MOVED_TREE_MAX_ENTRIES:
                            raise _GuardStop("Too many items to check every blocked path")
                        child = current / entry.name
                        self._check_blocked_key(child)
                        if entry.is_symlink():
                            self._check_blocked(child)
        finally:
            os.close(top)

    def create_folder(self, path: Path) -> tuple[int, int]:
        """Create one folder relative to its held parent; no string-based mkdir."""
        parent = _open_dir(path.parent)
        try:
            actual = _fd_path(parent) / path.name
            self._guard("create_folder", actual, actual, False)
            descriptor = _create_directory_at(parent, path.name, 0o777)
            try:
                return _identity(os.fstat(descriptor))
            finally:
                os.close(descriptor)
        finally:
            os.close(parent)

    def _is_undo_trash_path(self, item: Path, original: Path) -> bool:
        """Check a receipt's Trash parent without resolving a redirected Trash."""
        candidates = self._trash_directory_candidates(src_path=original)
        if item.parent not in candidates:
            return False
        try:
            parent = _open_dir(item.parent)  # no-follow, current user's directory
        except _GuardStop:
            return False
        try:
            return _fd_path(parent) == item.parent
        finally:
            os.close(parent)

    def _put_back_from_trash(self, trash_item: Path, original: Path, *,
                             expect_identity: tuple[int, int]) -> None:
        """Undo a trashing (an approved plan's delete or overwrite): move ``trash_item``
        out of the Trash to ``original`` with the one move primitive. The source must sit
        directly in one of the Trash folders this engine uses for ``original``; the
        destination meets the files rules (write guard, blocked set, every entry judged);
        it never replaces anything; the item must still be the one that was trashed."""
        if not self._is_undo_trash_path(trash_item, original):
            raise FileChangedError(f"{trash_item} is not in the Trash any more")
        self._check_blocked(original)
        self._guard("copy", trash_item, original, False)

        def verify(kernel_src: Path, kernel_dest: Path) -> None:
            if kernel_src.parent != trash_item.parent:
                raise FileChangedError(f"{kernel_src} is not in the Trash any more")
            self._guard("copy", kernel_src, kernel_dest, False)

        entry_guard = self._entry_guard

        def check_entry(written: Path, removed: Path | None, relative: Path, directory: bool) -> None:
            self._check_blocked(written)
            if entry_guard is not None:
                entry_guard("copy", written, None, relative, directory)

        self._journal({"phase": "before_mutation", "op": "put_back", "src": str(trash_item),
                       "dest": str(original)})
        _move_fd_relative(trash_item, original, verify, check_entry, self._move_path_to_trash,
                          expect_identity=expect_identity, undo=self._undo_origin.get())
        self._journal({"phase": "after_mutation", "op": "put_back", "src": str(trash_item),
                       "dest": str(original)})

    def _prepare_parents(self, kind: str, source: Path, destination: Path) -> None:
        """Create missing parents without following a replaced intermediate link."""
        directory = os.open("/", _DIR_FLAGS)
        try:
            for name in destination.parent.parts[1:]:
                try:
                    child = os.open(name, _DIR_FLAGS, dir_fd=directory)
                except FileNotFoundError:
                    actual = _fd_path(directory) / name
                    self._guard(kind, source, actual, False)
                    if os.fstat(directory).st_uid != os.getuid():
                        raise _GuardStop("Cannot create folders in a directory owned by another user")
                    os.mkdir(name, dir_fd=directory)
                    child = os.open(name, _DIR_FLAGS, dir_fd=directory)
                os.close(directory)
                directory = child
        finally:
            os.close(directory)

    def _apply_move_rename(
        self,
        *,
        op_kind: str,
        src_path: Path,
        dest_path: Path | None,
        overwrite_policy_raw: str,
        dry_run: bool,
        verify_after: bool,
        operation_index: int,
        results: list[dict[str, Any]],
        expect_identity: tuple[int, int] | None = None,
    ) -> tuple[int, int] | None:
        """Apply a move or rename operation. ``expect_identity`` (an undo): the source's
        (st_dev, st_ino) must still be these right before it moves."""
        if dest_path is None:
            raise _OpError("Missing destination path")
        if not src_path.exists():
            raise _OpError(f"Source does not exist: {src_path}")

        try:
            resolved_dest, destination_conflict = self._resolve_destination_with_policy(
                destination=dest_path,
                overwrite_policy=overwrite_policy_raw,
            )
        except ValueError as exc:
            raise _OpError(str(exc)) from exc

        overwrite_details: dict[str, Any] = {}

        if dry_run:
            will_overwrite = bool(destination_conflict and overwrite_policy_raw == "overwrite")
            results.append(
                {
                    "index": operation_index,
                    "op": op_kind,
                    "ok": True,
                    "dry_run": True,
                    "src": str(src_path),
                    "dest": str(resolved_dest),
                    "overwrite_policy": overwrite_policy_raw,
                    "destination_conflict": destination_conflict,
                    "will_overwrite": will_overwrite,
                }
            )
            return None

        self._guard(op_kind, src_path, resolved_dest,
                    bool(destination_conflict and overwrite_policy_raw == "overwrite"))

        if destination_conflict and overwrite_policy_raw == "overwrite":
            try:
                self._journal(
                    {
                        "phase": "before_overwrite_cleanup",
                        "op": op_kind,
                        "index": operation_index,
                        "path": str(resolved_dest),
                    }
                )
                overwritten_trashed, overwritten_identity = self._trash_with_identity(resolved_dest)
                self._journal(
                    {
                        "phase": "after_overwrite_cleanup",
                        "op": op_kind,
                        "index": operation_index,
                        "path": str(resolved_dest),
                        "trashed_to": str(overwritten_trashed),
                        "landed_identity": overwritten_identity,
                    }
                )
            except (PermissionError, OSError) as overwrite_exc:
                raise _OpError(
                    f"Overwrite destination cleanup failed: {overwrite_exc}"
                ) from overwrite_exc
            overwrite_details = {
                "overwritten_destination": str(resolved_dest),
                "overwritten_destination_trashed_to": str(overwritten_trashed),
            }

        self._journal(
            {
                "phase": "before_mutation",
                "op": op_kind,
                "index": operation_index,
                "src": str(src_path),
                "dest": str(resolved_dest),
            }
        )
        if expect_identity is None:
            self._prepare_parents(op_kind, src_path, resolved_dest)

        def verify(kernel_src: Path, kernel_dest: Path) -> None:
            self._guard(op_kind, kernel_src, kernel_dest, False)

        entry_guard = self._entry_guard

        def check_entry(written: Path, removed: Path | None, relative: Path,
                        directory: bool) -> None:
            self._check_blocked(written)
            if removed is not None:
                self._check_blocked(removed)
            if entry_guard is not None:
                entry_guard(op_kind, written, removed, relative, directory)

        identity = _move_fd_relative(src_path, resolved_dest, verify, check_entry, self._move_path_to_trash,
                          expect_identity=expect_identity, undo=self._undo_origin.get())
        self._journal(
            {
                "phase": "after_mutation",
                "landed_identity": identity,
                "op": op_kind,
                "index": operation_index,
                "src": str(src_path),
                "dest": str(resolved_dest),
            }
        )

        verification_error = (
            self._verify_apply_result(
                op_kind=op_kind,
                src_path=src_path,
                dest_path=resolved_dest,
            )
            # For an undo the exclusive rename has already landed the verified item.
            # A later user change to either path cannot undo that fact.
            if verify_after and expect_identity is None
            else None
        )
        if verification_error:
            raise _OpError(
                f"{verification_error} "
                f"(Note: the {op_kind} from '{src_path}' to "
                f"'{resolved_dest}' was already executed.)"
            )

        result_entry: dict[str, Any] = {
            "index": operation_index,
            "op": op_kind,
            "ok": True,
            "src": str(src_path),
            "dest": str(resolved_dest),
            "overwrite_policy": overwrite_policy_raw,
        }
        result_entry.update(overwrite_details)
        results.append(result_entry)
        return identity

    def _apply_copy(
        self,
        *,
        src_path: Path,
        dest_path: Path | None,
        overwrite_policy_raw: str,
        dry_run: bool,
        verify_after: bool,
        operation_index: int,
        results: list[dict[str, Any]],
    ) -> tuple[int, int] | None:
        """Apply a copy operation."""
        if dest_path is None:
            raise _OpError("Missing destination path")
        if not src_path.exists():
            raise _OpError(f"Source does not exist: {src_path}")

        try:
            resolved_dest, destination_conflict = self._resolve_destination_with_policy(
                destination=dest_path,
                overwrite_policy=overwrite_policy_raw,
            )
        except ValueError as exc:
            raise _OpError(str(exc)) from exc

        overwrite_details: dict[str, Any] = {}

        if dry_run:
            will_overwrite = bool(destination_conflict and overwrite_policy_raw == "overwrite")
            results.append(
                {
                    "index": operation_index,
                    "op": "copy",
                    "ok": True,
                    "dry_run": True,
                    "src": str(src_path),
                    "dest": str(resolved_dest),
                    "overwrite_policy": overwrite_policy_raw,
                    "destination_conflict": destination_conflict,
                    "will_overwrite": will_overwrite,
                }
            )
            return None

        self._guard("copy", src_path, resolved_dest,
                    bool(destination_conflict and overwrite_policy_raw == "overwrite"))

        if destination_conflict and overwrite_policy_raw == "overwrite":
            try:
                self._journal(
                    {
                        "phase": "before_overwrite_cleanup",
                        "op": "copy",
                        "index": operation_index,
                        "path": str(resolved_dest),
                    }
                )
                overwritten_trashed, overwritten_identity = self._trash_with_identity(resolved_dest)
                self._journal(
                    {
                        "phase": "after_overwrite_cleanup",
                        "op": "copy",
                        "index": operation_index,
                        "path": str(resolved_dest),
                        "trashed_to": str(overwritten_trashed),
                        "landed_identity": overwritten_identity,
                    }
                )
            except (PermissionError, OSError) as overwrite_exc:
                raise _OpError(
                    f"Overwrite destination cleanup failed: {overwrite_exc}"
                ) from overwrite_exc
            overwrite_details = {
                "overwritten_destination": str(resolved_dest),
                "overwritten_destination_trashed_to": str(overwritten_trashed),
            }

        self._journal(
            {
                "phase": "before_mutation",
                "op": "copy",
                "index": operation_index,
                "src": str(src_path),
                "dest": str(resolved_dest),
            }
        )
        self._prepare_parents("copy", src_path, resolved_dest)
        def verify(kernel_dest: Path) -> None:
            self._guard("copy", src_path, kernel_dest, False)

        entry_guard = self._entry_guard

        def check_entry(written: Path, removed: Path | None, relative: Path,
                        directory: bool) -> None:
            self._check_blocked(written)
            if removed is not None:
                self._check_blocked(removed)
            if entry_guard is not None:
                entry_guard("copy", written, removed, relative, directory)

        if src_path.is_dir():
            identity = _copy_tree_nofollow(src_path, resolved_dest, verify, check_entry)
        else:
            identity = _copy_file_nofollow(src_path, resolved_dest, verify, self._check_blocked)
        self._journal(
            {
                "phase": "after_mutation",
                "landed_identity": identity,
                "op": "copy",
                "index": operation_index,
                "src": str(src_path),
                "dest": str(resolved_dest),
            }
        )

        verification_error = (
            self._verify_apply_result(
                op_kind="copy",
                src_path=src_path,
                dest_path=resolved_dest,
            )
            if verify_after
            else None
        )
        if verification_error:
            raise _OpError(
                f"{verification_error} "
                f"(Note: the copy from '{src_path}' to "
                f"'{resolved_dest}' was already executed.)"
            )

        result_entry: dict[str, Any] = {
            "index": operation_index,
            "op": "copy",
            "ok": True,
            "src": str(src_path),
            "dest": str(resolved_dest),
            "overwrite_policy": overwrite_policy_raw,
        }
        result_entry.update(overwrite_details)
        results.append(result_entry)
        return identity

    def _apply_delete(
        self,
        *,
        src_path: Path,
        hard_delete_enabled: bool,
        dry_run: bool,
        verify_after: bool,
        operation_index: int,
        stop_on_error: bool,
        results: list[dict[str, Any]],
    ) -> bool | None:
        """Apply a delete operation.

        Returns ``True`` on success, ``None`` on trash failure
        (caller should count as failure and possibly stop).
        """
        if not src_path.exists():
            raise _OpError(f"Source does not exist: {src_path}")

        if dry_run:
            delete_mode = "hard" if hard_delete_enabled else "trash"
            results.append(
                {
                    "index": operation_index,
                    "op": "delete",
                    "ok": True,
                    "dry_run": True,
                    "src": str(src_path),
                    "delete_mode": delete_mode,
                    "is_dir": src_path.is_dir(),
                }
            )
            return True

        self._guard("delete", src_path, None, False)

        # Soft delete (trash).
        try:
            self._journal(
                {
                    "phase": "before_mutation",
                    "op": "delete",
                    "index": operation_index,
                    "src": str(src_path),
                    "delete_mode": "trash",
                }
            )
            trashed_path, identity = self._trash_with_identity(src_path)
            self._journal(
                {
                    "phase": "after_mutation",
                    "op": "delete",
                    "index": operation_index,
                    "src": str(src_path),
                    "delete_mode": "trash",
                    "trashed_to": str(trashed_path),
                    "landed_identity": identity,
                }
            )
            verification_error = (
                self._verify_apply_result(
                    op_kind="delete",
                    src_path=src_path,
                    dest_path=None,
                )
                if verify_after
                else None
            )
            if verification_error:
                raise _OpError(
                    f"{verification_error} (Note: the delete of '{src_path}' was already executed.)"
                )
            results.append(
                {
                    "index": operation_index,
                    "op": "delete",
                    "ok": True,
                    "src": str(src_path),
                    "delete_mode": "trash",
                    "trash_path": str(trashed_path),
                }
            )
            return True

        except (PermissionError, OSError) as trash_exc:
            # Safety: do NOT silently fall back to hard delete.
            results.append(
                {
                    "index": operation_index,
                    "op": "delete",
                    "ok": False,
                    "src": str(src_path),
                    "error": (f"Trash failed: {trash_exc}. No permanent deletion was attempted."),
                }
            )
            return None


# ---------------------------------------------------------------------------
# Internal exception for op-level errors (never crosses plugin boundary)
# ---------------------------------------------------------------------------


# Ruling 81a (fifth addendum): copies and moves work fd-relative. A folder is opened
# once (O_DIRECTORY | O_NOFOLLOW), its kernel path checked, and everything below it is
# created and opened relative to that descriptor, so swapping a just-created folder for
# a symlink can't redirect a write. Test seam: called after each folder is created.
_after_mkdir: Callable[[int, str], None] | None = None
_MAX_COPY_DEPTH = 64
_CLOEXEC = getattr(os, "O_CLOEXEC", 0)
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | _CLOEXEC


def _fd_path(fd: int) -> Path:
    """The kernel's path of an open folder (F_GETPATH): no string resolution."""
    import fcntl

    raw = fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024))  # type: ignore[attr-defined]
    return Path(os.fsdecode(raw.split(b"\0", 1)[0]))


def _open_dir(name: str | Path, dir_fd: int | None = None) -> int:
    """Open a folder without following any symlink, and check it is a folder this
    user owns; anything else stops the operation."""
    try:
        if dir_fd is None:
            fd = open_directory(Path(name))
        else:
            if str(name) in {"", ".", ".."} or "/" in str(name):
                raise ValueError("Expected one directory entry name")
            fd = os.open(name, _DIR_FLAGS, dir_fd=dir_fd)
    except OSError as exc:
        raise _GuardStop(f"{name} is not a plain folder (a symlink or missing): {exc}") from exc
    status = os.fstat(fd)
    if not stat.S_ISDIR(status.st_mode) or status.st_uid != os.getuid():
        os.close(fd)
        raise _GuardStop(f"{name} is not a folder owned by this user")
    return fd


def _copy_times(source_status: os.stat_result, fd: int) -> None:
    os.fchmod(fd, stat.S_IMODE(source_status.st_mode))
    if os.utime in os.supports_fd:
        os.utime(fd, ns=(source_status.st_atime_ns, source_status.st_mtime_ns))


def _identity(status: os.stat_result) -> tuple[int, int]:
    return status.st_dev, status.st_ino


def _create_directory_at(parent: int, name: str, mode: int) -> int:
    """Create and open a directory before exposing its final name."""
    staged = _STAGING_PREFIX + secrets.token_hex(16)
    os.mkdir(staged, mode, dir_fd=parent)
    descriptor = _open_dir(staged, parent)
    try:
        _rename_excl(parent, staged, parent, name)
    except BaseException:
        # Leave any replacement untouched. Only discard our own empty staging folder.
        try:
            entry = os.stat(staged, dir_fd=parent, follow_symlinks=False)
            if os.path.samestat(entry, os.fstat(descriptor)):
                os.rmdir(staged, dir_fd=parent)
        except OSError:
            pass
        finally:
            os.close(descriptor)
        raise
    return descriptor


def _copy_file_at(source_fd: int, dest_name: str, dest_dir_fd: int) -> tuple[int, int]:
    """Copy an open regular file into a new name of an open folder (O_EXCL|O_NOFOLLOW)."""
    if not stat.S_ISREG(os.fstat(source_fd).st_mode):
        raise _GuardStop("Source changed; not a regular file")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | _CLOEXEC
    fd = os.open(dest_name, flags, 0o600, dir_fd=dest_dir_fd)
    try:
        with os.fdopen(source_fd, "rb", closefd=False) as source, \
                os.fdopen(fd, "wb", closefd=False) as target:
            shutil.copyfileobj(source, target, 1024 * 1024)
        _copy_times(os.fstat(source_fd), fd)
        return _identity(os.fstat(fd))
    finally:
        os.close(fd)


#: Ruling 83d: called with (the entry's kernel path, where it came from or None, its
#: path relative to the op's top folder, is it a folder?) before a tree copy writes an
#: entry, and for every entry of a moved tree right after the rename.
EntryCheck = Callable[[Path, Path | None, Path, bool], None]
#: A moved tree larger than this can't be judged entry by entry, so the move is undone.
_MOVED_TREE_MAX_ENTRIES = 200_000


def _copy_dir_at(src_fd: int, dst_fd: int, depth: int,
                 check: EntryCheck | None = None, relative: Path = Path("."),
                 base: Path | None = None, origin: Path | None = None) -> None:
    """Copy the folder ``src_fd`` into ``dst_fd`` fd-relative. ``check`` judges every
    entry before it is written, at ``base/<relative>`` when the copy lands in a staging
    folder that is renamed to ``base`` afterwards (else at the kernel path it is written
    to), and with ``origin/<relative>`` as where it came from for a move."""
    if depth > _MAX_COPY_DEPTH:
        raise _OpError("Folder nesting is too deep to copy")
    with os.scandir(src_fd) as listing:
        names = [entry.name for entry in listing]
    for name in names:
        status = os.stat(name, dir_fd=src_fd, follow_symlinks=False)
        if stat.S_ISLNK(status.st_mode):
            raise _GuardStop(f"{name} is a symbolic link; files never copies links")
        if not stat.S_ISDIR(status.st_mode) and not stat.S_ISREG(status.st_mode):
            raise _GuardStop(f"{name} is not a regular file or folder; files never copies it")
        child = relative / name
        if check is not None:
            # Ruling 83d: judge the entry exactly where it is about to be written.
            written = base / child if base is not None else _fd_path(dst_fd) / name
            check(written, origin / child if origin is not None else None, child,
                  stat.S_ISDIR(status.st_mode))
        if stat.S_ISDIR(status.st_mode):
            child_src = _open_dir(name, src_fd)
            try:
                os.mkdir(name, 0o700, dir_fd=dst_fd)
                if _after_mkdir is not None:
                    _after_mkdir(dst_fd, name)
                child_dst = _open_dir(name, dst_fd)
                try:
                    _copy_dir_at(child_src, child_dst, depth + 1, check, child, base, origin)
                    _copy_times(os.fstat(child_src), child_dst)
                finally:
                    os.close(child_dst)
            finally:
                os.close(child_src)
        else:
            source_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | _CLOEXEC,
                                dir_fd=src_fd)
            try:
                if check is not None:
                    check(written, _fd_path(source_fd), child, False)
                _copy_file_at(source_fd, name, dst_fd)
            finally:
                os.close(source_fd)


def _judge_staged(parent_fd: int, staged: str, origin: Path, final: Path,
                  check: EntryCheck) -> None:
    """Ruling 83d (addendum): judge a tree staged at ``parent_fd/staged`` entry by entry,
    each at the path it will have once renamed to ``final`` (and ``origin/<relative>``,
    where it came from), walked fd-relative without following links. A symlink, an
    entry ``check`` refuses, or a tree too deep or too large to judge raises
    ``_GuardStop``."""
    count = 0

    def visit(dir_fd: int, relative: Path, depth: int) -> None:
        nonlocal count
        if depth > _MAX_COPY_DEPTH:
            raise _GuardStop("Folder nesting is too deep to check every moved item")
        with os.scandir(dir_fd) as listing:
            names = [entry.name for entry in listing]
        for child_name in names:
            count += 1
            if count > _MOVED_TREE_MAX_ENTRIES:
                raise _GuardStop(f"{final}: too many items to check every moved path")
            status = os.stat(child_name, dir_fd=dir_fd, follow_symlinks=False)
            child = relative / child_name
            if stat.S_ISLNK(status.st_mode):
                raise _GuardStop(f"{child} is a symbolic link; files never moves links")
            folder = stat.S_ISDIR(status.st_mode)
            check(final / child, origin / child, child, folder)
            if folder:
                child_fd = _open_dir(child_name, dir_fd)
                try:
                    visit(child_fd, child, depth + 1)
                finally:
                    os.close(child_fd)

    status = os.stat(staged, dir_fd=parent_fd, follow_symlinks=False)
    if stat.S_ISLNK(status.st_mode):
        raise _GuardStop(f"{origin} is a symbolic link; files never moves links")
    # The top itself again: it may have been swapped since the write guard judged it.
    check(final, origin, Path("."), stat.S_ISDIR(status.st_mode))
    if stat.S_ISDIR(status.st_mode):
        top_fd = _open_dir(staged, parent_fd)
        try:
            visit(top_fd, Path("."), 0)
        finally:
            os.close(top_fd)


def _open_parent(dest: Path, verify: Callable[[Path], None] | None) -> int:
    """Open ``dest``'s folder (the one string resolution), then judge the path the
    kernel reports for it plus the final name."""
    parent_fd = _open_dir(dest.parent)
    try:
        if verify is not None:
            verify(_fd_path(parent_fd) / dest.name)
    except BaseException:
        os.close(parent_fd)
        raise
    return parent_fd


def _copy_file_nofollow(src: Path, dest: Path,
                        verify: Callable[[Path], None] | None = None,
                        verify_source: Callable[[Path], None] | None = None) -> tuple[int, int]:
    """``shutil.copy2`` for one file, without following a link at either end: the source
    opens with O_NOFOLLOW, the destination is created with O_EXCL | O_NOFOLLOW relative
    to its verified folder."""
    with open_regular(src) as source:
        parent_fd = _open_parent(dest, verify)
        try:
            if verify_source is not None:
                verify_source(_fd_path(source.fileno()))
            return _copy_file_at(source.fileno(), dest.name, parent_fd)
        finally:
            os.close(parent_fd)


def _copy_tree_nofollow(src: Path, dest: Path,
                        verify: Callable[[Path], None] | None = None,
                        check: EntryCheck | None = None) -> tuple[int, int]:
    """Copy a folder tree fd-relative on both sides (Ruling 81a, fifth addendum). No
    step re-resolves a path string after its first open; a symlink met anywhere stops
    the copy; each folder's descriptors are closed as the walk leaves it. ``check``
    judges every entry before it is written (Ruling 83d)."""
    src_fd = _open_dir(src)
    try:
        parent_fd = _open_parent(dest, verify)
        try:
            dst_fd = _create_directory_at(parent_fd, dest.name, 0o700)
        finally:
            os.close(parent_fd)
        try:
            _copy_dir_at(src_fd, dst_fd, 0, check, origin=_fd_path(src_fd))
            _copy_times(os.fstat(src_fd), dst_fd)
            return _identity(os.fstat(dst_fd))
        finally:
            os.close(dst_fd)
    finally:
        os.close(src_fd)


#: Ruling 83d (addendum): a move is staged under this hidden name in the destination's
#: folder, judged there, and only then renamed to its final name.
_STAGING_PREFIX = ".aiagent-staging-"
_RENAME_EXCL = 0x00000004  # <sys/stdio.h>: renameatx_np fails if the target exists


def _renameatx_np() -> Any:
    try:
        function = ctypes.CDLL(None, use_errno=True).renameatx_np
    except (AttributeError, OSError):
        return None
    function.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p,
                         ctypes.c_uint]
    function.restype = ctypes.c_int
    return function


_RENAMEATX_NP = _renameatx_np()


def _rename_excl(src_fd: int, src_name: str, dst_fd: int, dst_name: str) -> None:
    """renameat that never replaces an existing ``dst_name`` (RENAME_EXCL on macOS;
    elsewhere a check right before the rename)."""
    if _RENAMEATX_NP is not None:
        if _RENAMEATX_NP(src_fd, os.fsencode(src_name), dst_fd, os.fsencode(dst_name),
                         _RENAME_EXCL) != 0:
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code), dst_name)
        return
    try:
        os.stat(dst_name, dir_fd=dst_fd, follow_symlinks=False)
    except FileNotFoundError:
        os.rename(src_name, dst_name, src_dir_fd=src_fd, dst_dir_fd=dst_fd)
        return
    raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), dst_name)


def _undo_staging(staged_parent: int, staged: str, src_parent: int, src_name: str) -> None:
    """Put a staged tree back under its original name (test seam)."""
    _rename_excl(staged_parent, staged, src_parent, src_name)


def _strip_exec_at(parent_fd: int, name: str) -> list[str]:
    """Clear the exec bits of every regular file at or under ``parent_fd/name``,
    fd-relative and never through a link. Returns what could not be changed."""
    failed: list[str] = []

    def strip(dir_fd: int, entry: str, shown: str) -> None:
        try:
            status = os.stat(entry, dir_fd=dir_fd, follow_symlinks=False)
            if stat.S_ISREG(status.st_mode) and status.st_mode & 0o111:
                os.chmod(entry, stat.S_IMODE(status.st_mode) & ~0o111, dir_fd=dir_fd,
                         follow_symlinks=False)
            elif stat.S_ISDIR(status.st_mode):
                child_fd = _open_dir(entry, dir_fd)
                try:
                    with os.scandir(child_fd) as listing:
                        names = [item.name for item in listing]
                    for child in names:
                        strip(child_fd, child, f"{shown}/{child}")
                finally:
                    os.close(child_fd)
        except (OSError, _OpError) as exc:
            failed.append(f"{shown}: {exc}")

    strip(parent_fd, name, name)
    return failed


def _quarantine(parent_fd: int, staged: str, trash: Callable[[Path], Path] | None) -> str:
    """A refused tree that could not be put back: make it non-executable and move it to
    the Trash (never deleted for good). Returns exactly what happened."""
    where = _fd_path(parent_fd) / staged
    failed = _strip_exec_at(parent_fd, staged)
    stripped = ("its files were made non-executable" if not failed else
                "its files were made non-executable except " + "; ".join(failed[:5]))
    if trash is None:
        return f"{stripped}; it is at {where}"
    try:
        trashed = trash(where)
    except OSError as exc:
        return f"{stripped}; it could not be moved to the Trash ({exc}) and is at {where}"
    return f"{stripped} and it was moved to the Trash at {trashed}"


def _with_note(stop: BaseException, note: str) -> BaseException:
    """``stop`` with ``note`` appended, as an _OpError the plan reports."""
    if isinstance(stop, _OpError):
        stop.args = (f"{stop.args[0]} ({note})",)
        return stop
    return _OpError(f"{stop} ({note})")


class FileChangedError(Exception):
    """The item, or its folder, is not the one that was checked (an undo stops)."""


def _require_identity(parent: int, name: str, expected: tuple[int, int],
                      fingerprint: UndoFingerprint | None = None) -> None:
    try:
        status = os.stat(name, dir_fd=parent, follow_symlinks=False)
    except FileNotFoundError:
        raise FileChangedError("The checked item is gone") from None
    if (status.st_dev, status.st_ino) != expected:
        raise FileChangedError("The item is not the one that was checked")
    if fingerprint is not None and not verify_full(_fd_path(parent) / name, fingerprint):
        raise FileChangedError("The item changed after it was checked")


def _move_fd_relative(src: Path, dest: Path,
                      verify: Callable[[Path, Path], None] | None = None,
                      check: EntryCheck | None = None,
                      trash: Callable[[Path], Path] | None = None,
                      *, expect_identity: tuple[int, int] | None = None,
                      undo: _UndoContext | None = None) -> tuple[int, int]:
    """Move/rename fail-closed (Ruling 83d addendum). Both folders are opened once
    (O_NOFOLLOW) and judged by their kernel paths. The source is renamed, exclusively,
    to a hidden staging name in the destination's folder; ``check`` judges every entry
    there at its final path; only then is it renamed (exclusively) to the final name.
    On a stop the staged tree is renamed back; if that fails it is quarantined
    (non-executable, in the Trash). Across volumes the tree is copied fd-relative with
    the same per-entry check into staging, renamed into place, and the source then goes
    to the Trash."""
    src_parent = _open_dir(src.parent)
    try:
        dst_parent = _open_dir(dest.parent)
        try:
            kernel_src = _fd_path(src_parent) / src.name
            kernel_dest = _fd_path(dst_parent) / dest.name
            if verify is not None:
                verify(kernel_src, kernel_dest)
            if expect_identity is not None:
                _require_identity(src_parent, src.name, expect_identity)
            identity = _identity(os.stat(src.name, dir_fd=src_parent, follow_symlinks=False))
            staged = _STAGING_PREFIX + secrets.token_hex(8)
            try:
                _rename_excl(src_parent, src.name, dst_parent, staged)
            except OSError as exc:
                # A receipt reversal can move only the verified inode. Copying across
                # volumes would change its identity and break chained undo checks.
                if exc.errno != errno.EXDEV or expect_identity is not None:
                    raise
                return _move_across_volumes(src_parent, src.name, dst_parent, dest.name,
                                            kernel_src, kernel_dest, check, trash)
            try:
                if check is not None:
                    _judge_staged(dst_parent, staged, kernel_src, kernel_dest, check)
                if expect_identity is not None:
                    if _fd_path(src_parent) != kernel_src.parent or _fd_path(dst_parent) != kernel_dest.parent:
                        raise FileChangedError("A checked folder moved during undo")
                    _require_identity(dst_parent, staged, expect_identity,
                                      undo.fingerprint if undo else None)
                    if undo is not None and undo.before_commit is not None:
                        undo.before_commit()
                _rename_excl(dst_parent, staged, dst_parent, dest.name)
                return identity
            except Exception as stop:
                try:
                    _undo_staging(dst_parent, staged, src_parent, src.name)
                except OSError as exc:
                    note = (f"the move could not be undone ({exc}); "
                            + _quarantine(dst_parent, staged, trash))
                else:
                    if expect_identity is not None:
                        raise
                    note = "the move was undone"
                raise _with_note(stop, note) from stop
        finally:
            os.close(dst_parent)
    finally:
        os.close(src_parent)


def _move_across_volumes(src_parent: int, src_name: str, dst_parent: int, dest_name: str,
                         kernel_src: Path, kernel_dest: Path, check: EntryCheck | None,
                         trash: Callable[[Path], Path] | None) -> tuple[int, int]:
    """Ruling 83d (addendum): a move to another volume is a checked fd-relative copy into
    staging, renamed into place once complete, then the source to the Trash."""
    if trash is None:
        raise _OpError("A move to another volume needs the Trash for the original")
    status = os.stat(src_name, dir_fd=src_parent, follow_symlinks=False)
    if stat.S_ISLNK(status.st_mode):
        raise _GuardStop(f"{kernel_src} is a symbolic link; files never moves links")
    if not stat.S_ISDIR(status.st_mode) and not stat.S_ISREG(status.st_mode):
        raise _GuardStop(f"{kernel_src} is not a regular file or folder; files never moves it")
    if check is not None:
        check(kernel_dest, kernel_src, Path("."), stat.S_ISDIR(status.st_mode))
    staged = _STAGING_PREFIX + secrets.token_hex(8)
    try:
        if stat.S_ISDIR(status.st_mode):
            src_fd = _open_dir(src_name, src_parent)
            try:
                os.mkdir(staged, 0o700, dir_fd=dst_parent)
                dst_fd = _open_dir(staged, dst_parent)
                try:
                    _copy_dir_at(src_fd, dst_fd, 0, check, Path("."), kernel_dest, kernel_src)
                    _copy_times(os.fstat(src_fd), dst_fd)
                    identity = _identity(os.fstat(dst_fd))
                finally:
                    os.close(dst_fd)
            finally:
                os.close(src_fd)
        else:
            source_fd = os.open(src_name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | _CLOEXEC,
                                dir_fd=src_parent)
            try:
                if check is not None:
                    check(kernel_dest, _fd_path(source_fd), Path("."), False)
                identity = _copy_file_at(source_fd, staged, dst_parent)
            finally:
                os.close(source_fd)
        _rename_excl(dst_parent, staged, dst_parent, dest_name)
    except Exception as stop:
        try:
            os.stat(staged, dir_fd=dst_parent, follow_symlinks=False)
        except FileNotFoundError:
            note = "nothing was moved"
        else:
            note = "nothing was moved; the partial copy: " + _quarantine(dst_parent, staged, trash)
        raise _with_note(stop, note) from stop
    try:
        trash(kernel_src)
    except OSError as exc:
        raise _OpError(f"Copied to {kernel_dest}, but the original could not be moved to "
                       f"the Trash: {exc}") from exc
    return identity


class _OpError(Exception):
    """Operation-level error raised inside per-op helpers.

    Caught at the plugin boundary and converted to result entries.
    Mirrors ``ToolExecutionError`` attributes for error reporting.
    """

    def __init__(
        self,
        message: str,
        *,
        error_type: str = "internal",
        retryable: bool = False,
    ) -> None:
        super().__init__(message)
        self.error_type = error_type
        self.retryable = retryable


class _GuardStop(_OpError, ValueError):
    """A run-time protected-path refusal: stops this op and every later op."""

    def __init__(self, message: str) -> None:
        super().__init__(message, error_type="permission")
