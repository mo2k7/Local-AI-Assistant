"""Reviewed plans and small reversible changes using the established operation engine."""

import copy
import hashlib
import json
import threading
import unicodedata
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools._path_security import normalize_user_path
from agent_host.adapters.tools.files.operation_engine import FileOperationEngine
from agent_host.adapters.tools.files.plan import FilePlanBuilder
from agent_host.adapters.tools.files.undo import UndoStore, fingerprint
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.contracts.types.result import Failure


def _display(value: Any) -> str:
    """JSON-quoted path for the approval card. Format characters (bidi overrides,
    isolates, zero-width, BOM) are escaped so a name cannot display misleadingly."""
    text = json.dumps(value, ensure_ascii=False)
    return "".join(
        f"\\u{ord(ch):04x}" if unicodedata.category(ch) == "Cf" else ch for ch in text
    )


# A direct (unapproved) copy is bounded so it cannot fill the disk without review.
DIRECT_COPY_MAX_BYTES = 256 * 1024 * 1024


class FileChanges:
    def __init__(self, roots: Sequence[Path], *, plan_store: Any, operation_journal: Any = None):
        self.roots = tuple(roots)
        self.store = plan_store
        self.builder = FilePlanBuilder(plan_store=self.store, allowed_roots=roots)
        self.engine = FileOperationEngine(
            plan_store=self.store, allowed_roots=roots, operation_journal=operation_journal
        )
        self.undo = UndoStore()
        self.lock = threading.RLock()
        self.snapshots: dict[str, dict[Path, tuple | None]] = {}
        self.completed: dict[str, dict[str, Any]] = {}

    def path(self, raw: str, *, exists: bool = True) -> Path:
        result = normalize_user_path(raw, allowed_roots=self.roots, must_exist=exists)
        if isinstance(result, Failure):
            raise ValueError(result.error.message)
        if result.value in self.roots:
            raise ValueError("The allowed root itself cannot be changed")
        return result.value

    def propose(self, arguments: Mapping[str, Any]) -> dict[str, Any]:
        ops = [
            {
                "op": op["op"],
                "src": op["from"],
                "dest": op.get("to"),
                "overwrite_policy": op.get("overwrite_policy", "fail"),
            }
            for op in arguments["ops"]
        ]
        result = self.builder.execute({"ops": ops})
        if isinstance(result, Failure):
            raise ValueError(result.error.message)
        proposed = result.value
        plan_id = proposed["plan_id"]
        if not proposed["ok"]:
            self.store.delete_plan(plan_id)
            raise ValueError("; ".join(proposed["issues"]))
        try:
            snapshot: dict[Path, tuple | None] = {}
            for op in proposed["ops"]:
                source = self.path(op["src"], exists=False)
                snapshot[source] = fingerprint(source)
                if op.get("dest"):
                    destination = self.path(op["dest"], exists=False)
                    if destination == source or destination.is_relative_to(source):
                        raise ValueError("Destination cannot be the source or inside it")
                    snapshot[destination] = fingerprint(destination)
            active = set(self.store.list_plans())
            self.snapshots = {key: value for key, value in self.snapshots.items() if key in active}
            self.snapshots[plan_id] = snapshot
            lines = self.diff_lines(proposed["ops"])
            return {
                "ok": True,
                "plan_id": plan_id,
                "summary": f"{len(ops)} file change(s)",
                "diff_lines": lines,
                "ops": proposed["ops"],
                "approval_required": True,
            }
        except Exception:
            self.store.delete_plan(plan_id)
            raise

    @staticmethod
    def diff_lines(ops: list[dict[str, Any]]) -> list[str]:
        lines = []
        for op in ops:
            source = _display(op["src"])
            destination = _display(op.get("dest"))
            if op["op"] == "delete":
                lines.append(f"DELETE {source} → Trash")
            else:
                policy = op.get("overwrite_policy", "fail")
                lines.append(f"{op['op'].upper()} {source} → {destination} (conflict: {policy})")
        return lines

    def review(self, plan_id: str) -> tuple[str, ApprovalRequest]:
        with self.lock:
            plan = self.store.get_plan(plan_id)
            if plan is None:
                raise ValueError("Unknown or expired plan_id")
            digest = hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()
            request = ApprovalRequest(
                tool="files",
                title="Apply file changes",
                detail="\n".join(self.diff_lines(plan["ops"])),
                reasons=("Apply the exact reviewed file-operation plan",),
                # Deletion and overwriting (the existing destination goes to the
                # Trash) are the irreversible-looking changes.
                risk="high" if any(
                    op["op"] == "delete" or op.get("overwrite_policy") == "overwrite"
                    for op in plan["ops"]
                ) else "medium",
                offers_always=False,
                requires_owner_auth=False,
            )
            return digest, request

    def apply(self, arguments: Mapping[str, Any], *, approved_digest: str | None) -> dict[str, Any]:
        plan_id = str(arguments["plan_id"])
        if plan_id in self.completed:
            return {**copy.deepcopy(self.completed[plan_id]), "idempotent_replay": True}
        digest, _ = self.review(plan_id)
        if not approved_digest or digest != approved_digest:
            raise ValueError("Owner approval is required for this exact file plan")
        for path, expected in self.snapshots[plan_id].items():
            self.path(str(path), exists=False)
            if fingerprint(path) != expected:
                raise ValueError("Files changed after proposal; create and review a new plan")
        result = self.engine.execute(
            {
                "plan_id": plan_id,
                "verify_after": arguments.get("verify_after", True),
                "stop_on_error": arguments.get("stop_on_error", False),
                "idempotency_key": f"files:{plan_id}",
            }
        )
        if isinstance(result, Failure):
            raise ValueError(result.error.message)
        self.completed[plan_id] = copy.deepcopy(result.value)
        while len(self.completed) > 200:
            self.completed.pop(next(iter(self.completed)))
        return result.value

    def item_path(self, raw: str) -> Path:
        """An existing item itself: a symlink stays the link, never its target."""
        lexical = Path(raw).expanduser()
        if lexical.is_symlink():
            result = normalize_user_path(
                raw, allowed_roots=self.roots, must_exist=False,
                operate_on_symlink_path=True, check_target_root=False,
            )
            if isinstance(result, Failure):
                raise ValueError(result.error.message)
            if result.value in self.roots:
                raise ValueError("The allowed root itself cannot be changed")
            return result.value
        return self.path(raw)

    @staticmethod
    def _single_file(source: Path, action: str) -> None:
        """Direct changes touch one regular file; folders need a reviewed plan."""
        if source.is_dir():  # Also true for a symlink to a folder.
            raise ValueError(
                f"Direct {action} changes one file only; to {action} a folder, use "
                "action=propose with the op, then action=apply after the owner approves it"
            )
        if not source.is_symlink() and not source.is_file():
            raise ValueError(f"Direct {action} needs a regular file")

    def direct(self, arguments: Mapping[str, Any]) -> dict[str, Any]:
        action = str(arguments["action"])
        if action == "undo":
            return self.reverse(str(arguments["undo_token"]))
        if action == "rename":
            source = self.item_path(str(arguments["path"]))
        else:
            source = self.path(str(arguments["path"]), exists=action != "create_folder")
        if action == "create_folder":
            if source.exists() or not source.parent.is_dir():
                raise ValueError("Folder already exists or its parent is missing")
            self.engine._journal({"phase": "before_mutation", "op": action, "path": str(source)})
            source.mkdir()
            token = self.undo.add(action, source)
            self.engine._journal({"phase": "after_mutation", "op": action, "path": str(source)})
            return {"ok": True, "path": str(source), "undo_token": token}
        self._single_file(source, action)
        if action == "copy":
            size = source.stat().st_size
            if size > DIRECT_COPY_MAX_BYTES:
                raise ValueError(
                    f"Direct copy is limited to {DIRECT_COPY_MAX_BYTES // 1024**2} MB "
                    f"(this file is {size / 1024**2:.0f} MB); use action=propose with a "
                    "copy op, then action=apply after the owner approves it"
                )
        if action == "rename":
            name = str(arguments["new_name"])
            if name in {"", ".", ".."} or "/" in name or "\\" in name or "\0" in name:
                raise ValueError("new_name must be one filename; moves require propose/apply")
            destination = self.path(str(source.with_name(name)), exists=False)
        else:
            destination = self.path(str(arguments["to"]), exists=False)
        if destination.exists() or destination.is_symlink():
            raise ValueError("Destination already exists")
        if destination.is_relative_to(source) or not destination.parent.is_dir():
            raise ValueError("Destination must have an existing parent outside the source")
        results: list[dict[str, Any]] = []
        options: dict[str, Any] = dict(
            src_path=source,
            dest_path=destination,
            overwrite_policy_raw="fail",
            dry_run=False,
            verify_after=True,
            operation_index=0,
            results=results,
        )
        if action == "rename":
            self.engine._apply_move_rename(op_kind="rename", **options)
        else:
            self.engine._apply_copy(**options)
        token = self.undo.add(action, destination, source if action == "rename" else None)
        return {"ok": True, "path": str(destination), "undo_token": token}

    def reverse(self, token: str) -> dict[str, Any]:
        record = self.undo.get(token)
        current = self.item_path(str(record.path))
        if record.original is not None:
            original = self.path(str(record.original), exists=False)
            if original.exists() or original.is_symlink():
                raise ValueError("Cannot undo: original path now contains another item")
            results: list[dict[str, Any]] = []
            self.engine._apply_move_rename(
                op_kind="rename",
                src_path=current,
                dest_path=original,
                overwrite_policy_raw="fail",
                dry_run=False,
                verify_after=True,
                operation_index=0,
                results=results,
            )
        else:
            self.engine._journal({"phase": "before_mutation", "op": "undo", "path": str(current)})
            trashed = self.engine._move_path_to_trash(current)
            self.engine._journal(
                {
                    "phase": "after_mutation",
                    "op": "undo",
                    "path": str(current),
                    "trashed_to": str(trashed),
                }
            )
        self.undo.records.pop(token, None)
        return {"ok": True, "undone": record.action}
