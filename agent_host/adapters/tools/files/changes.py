"""Reviewed plans and small reversible changes using the established operation engine."""

import copy
import hashlib
import json
import os
import threading
import unicodedata
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools._path_security import normalize_user_path, path_within_roots
from agent_host.adapters.tools.files.operation_engine import FileOperationEngine, _GuardStop
from agent_host.adapters.tools.files.plan import FilePlanBuilder
from agent_host.adapters.tools.files import protected as _protected
from agent_host.adapters.tools.files.protected import live_git_hook
from agent_host.adapters.tools.files.sensitive import sensitive_read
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

# Ruling 81a addendum: a folder op's tree is walked (no symlinks followed) to find the
# protected paths it would change or create; a larger tree counts as protected.
PROTECTION_WALK_MAX_ENTRIES = 20_000
_TOO_MANY = "too many items to check every path"


def protected_destination(path: Path, home: Path) -> str | None:
    """Module seam over the shared table (tests swap it)."""
    return _protected.protected_destination(path, home)


def _tree(root: Path) -> list[tuple[Path, bool]] | None:
    """``root``'s relative entries (``.`` first) with whether each is a symlink, or None
    past the walk bound. Symlinks are listed, never followed."""
    entries = [(Path("."), root.is_symlink())]
    if not root.is_dir() or root.is_symlink():
        return entries
    for folder, directories, names in os.walk(root, followlinks=False):
        base = Path(folder)
        for name in directories + names:
            entries.append(((base / name).relative_to(root), (base / name).is_symlink()))
            if len(entries) > PROTECTION_WALK_MAX_ENTRIES:
                return None
    return entries


def _has_git_component(path: Path) -> bool:
    return any(_protected.fold(part) == ".git" for part in path.parts)


def _under(root: Path, relative: Path) -> Path:
    return root if relative == Path(".") else root / relative


SYMLINK_INTO_PROTECTED_REFUSAL = (
    "{path} is a symlink that would land in a protected location, so files never "
    "places it"
)
RENAME_POLICY_REFUSAL = (
    "the 'rename' conflict policy can't be used for a change that touches a protected "
    "location (it would write a name nobody reviewed); use 'fail' or 'overwrite'"
)
SENSITIVE_DIRECT_REFUSAL = (
    "{path} may hold secrets (keys, tokens or credentials). A direct copy or rename "
    "would let it be read without the owner's card; use action=propose, then "
    "action=apply, so the owner approves it"
)
LIVE_HOOK_REFUSAL = (
    "{path} would be a git hook that runs on the owner's next git command, so files "
    "never writes it (a *.sample hook can't be renamed live either)"
)
PROTECTED_DIRECT_REFUSAL = (
    "{path} is a protected location (git internals or hooks, ~/Library, home dotfiles or "
    ".envrc): the owner's own tools run or load it later. Direct changes never write "
    "there; use action=propose, then action=apply, which needs the owner's Touch ID"
)


class FileChanges:
    def __init__(
        self, roots: Sequence[Path], *, plan_store: Any, operation_journal: Any = None,
        home: Path | None = None,
    ):
        self.roots = tuple(roots)
        self.home = (home if home is not None else Path.home()).expanduser().resolve()
        self.store = plan_store
        self.builder = FilePlanBuilder(plan_store=self.store, allowed_roots=roots)
        self.engine = FileOperationEngine(
            plan_store=self.store, allowed_roots=roots, operation_journal=operation_journal
        )
        self.undo = UndoStore()
        # Ruling 81a (third addendum): the engine asks before every single mutation.
        self._approved_owner_auth = False
        self.engine._write_guard = self._runtime_guard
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
                    if live_git_hook(destination):
                        raise ValueError(LIVE_HOOK_REFUSAL.format(path=destination))
                    snapshot[destination] = fingerprint(destination)
            _protected_now, refusals = self.assess(proposed["ops"])
            if refusals:
                raise ValueError(refusals[0])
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
            protected = self.protected_paths(plan["ops"])
            reasons = ["Apply the exact reviewed file-operation plan"]
            reasons += [f"Changes a protected location: {item}" for item in protected[:10]]
            if len(protected) > 10:
                reasons.append(f"…and {len(protected) - 10} more protected paths")
            secrets = self.sensitive_sources(plan["ops"])
            reasons += [f"Copies or moves a file that may hold secrets: {item}"
                        for item in secrets[:10]]
            if len(secrets) > 10:
                reasons.append(f"…and {len(secrets) - 10} more files that may hold secrets")
            request = ApprovalRequest(
                tool="files",
                title="Apply file changes",
                detail="\n".join(self.diff_lines(plan["ops"])),
                reasons=tuple(reasons),
                # Deletion and overwriting (the existing destination goes to the
                # Trash) are the irreversible-looking changes. Ruling 81a: a protected
                # destination (auto-run paths) needs Touch ID, as in the shell.
                risk="high" if protected or any(
                    op["op"] == "delete" or op.get("overwrite_policy") == "overwrite"
                    for op in plan["ops"]
                ) else "medium",
                offers_always=False,
                requires_owner_auth=bool(protected),
            )
            return digest, request

    def _is_protected(self, path: Path) -> bool:
        return bool(live_git_hook(path) or protected_destination(path, self.home))

    def protected_paths(self, ops: Sequence[Mapping[str, Any]]) -> list[str]:
        return self.assess(ops)[0]

    def sensitive_sources(self, ops: Sequence[Mapping[str, Any]]) -> list[str]:
        """Ruling 81b addendum: the entries of copy/move/rename source trees that the
        sensitive-read card covers (a tree past the walk bound counts), so the apply
        card carries that tier and a copy can't launder a secret past it."""
        found: list[str] = []
        for op in ops:
            if op.get("op") not in ("copy", "move", "rename"):
                continue
            source = self.path(str(op["src"]), exists=False)
            entries = _tree(source)
            if entries is None:
                found.append(f"{_display(str(source))} ({_TOO_MANY})")
                continue
            for relative, _link in entries:
                target = _under(source, relative)
                if sensitive_read(target, self.home):
                    text = _display(str(target))
                    if text not in found:
                        found.append(text)
        return found

    def assess(self, ops: Sequence[Mapping[str, Any]]) -> tuple[list[str], list[str]]:
        """Ruling 81a (+ both addenda): ``(protected, refusals)`` for a plan.

        Walked without following symlinks, bounded (past the bound = protected):
        - every path the op creates, ``<dest>/<each entry of the source tree>``, at the
          requested dest AND at the path the conflict policy would really write;
        - for move/rename/delete, every path it removes (the source tree);
        - for overwrite of an existing dest, every path in the tree it removes.
        A source tree with a symlink or a ``.git`` component is protected. A live git
        hook, or a symlink landing in a protected place, anywhere is refused; so is the
        ``rename`` policy on a protected op.
        """
        protected: list[str] = []
        refusals: list[str] = []

        def add(text: str) -> None:
            if text not in protected:
                protected.append(text)

        for op in ops:
            before = len(protected)
            kind = str(op.get("op"))
            policy = str(op.get("overwrite_policy", "fail"))
            source = self.path(str(op["src"]), exists=False)
            entries = _tree(source)
            if entries is None:
                add(f"{_display(str(source))} ({_TOO_MANY})")
                entries = [(Path("."), source.is_symlink())]
            elif any(link for _rel, link in entries[1:]) or _has_git_component(source) or any(
                _has_git_component(rel) for rel, _link in entries
            ):
                add(f"{_display(str(source))} (contains symlinks or a .git folder)")
            if kind in ("move", "rename", "delete"):
                for relative, _link in entries:
                    if self._is_protected(_under(source, relative)):
                        add(_display(str(_under(source, relative))))
            if op.get("dest"):
                requested = self.path(str(op["dest"]), exists=False)
                try:
                    written, _conflict = self.engine._resolve_destination_with_policy(
                        destination=requested, overwrite_policy=policy)
                except ValueError:
                    written = requested  # a fail-policy conflict: the op won't run
                for root in dict.fromkeys((requested, written)):
                    for relative, link in entries:
                        target = _under(root, relative)
                        if live_git_hook(target):
                            refusals.append(LIVE_HOOK_REFUSAL.format(path=_display(str(target))))
                        elif self._is_protected(target):
                            add(_display(str(target)))
                            if link:
                                refusals.append(SYMLINK_INTO_PROTECTED_REFUSAL.format(
                                    path=_display(str(target))))
                if policy == "overwrite" and (requested.exists() or requested.is_symlink()):
                    existing = _tree(requested)
                    if existing is None:
                        add(f"{_display(str(requested))} ({_TOO_MANY})")
                    else:
                        for relative, _link in existing:
                            if self._is_protected(_under(requested, relative)):
                                add(_display(str(_under(requested, relative))))
                if policy == "rename" and len(protected) > before:
                    refusals.append(RENAME_POLICY_REFUSAL)
        return protected, list(dict.fromkeys(refusals))

    def _runtime_guard(self, op_kind: str, src: Path, dest: Path | None,
                       overwrite: bool) -> None:
        """Ruling 81a (third addendum), the security boundary: right before the engine
        changes anything, judge the paths as they resolve NOW (the parent folder
        realpath'd, the final name not followed), so a link an earlier op of the same
        plan placed can't redirect a write. The plan-level walk only picks the card.

        Raises ``_GuardStop`` (this op and every later op stop) for a live git hook, a
        symlink at the destination, a placed link pointing into a protected place or
        outside the allowed folders, or a protected path the plan was not approved for
        with Touch ID.
        """
        approved = self._approved_owner_auth

        def real(path: Path) -> Path:
            return Path(os.path.realpath(path.parent)) / path.name

        def stop(message: str) -> None:
            raise _GuardStop(message)

        def judge(path: Path, *, created: bool) -> None:
            if not path_within_roots(path, self.roots):
                stop(f"{_display(str(path))} resolves outside the allowed folders")
            if created and live_git_hook(path):
                stop(LIVE_HOOK_REFUSAL.format(path=_display(str(path))))
            if not approved and self._is_protected(path):
                stop(f"{_display(str(path))} is a protected location and this plan was not "
                     "approved with Touch ID")

        if dest is not None:
            written = real(dest)
            judge(written, created=True)
            if os.path.islink(written) and not overwrite:
                stop(f"{_display(str(written))} is a symlink; files never writes through one")
            entries = _tree(src)
            if entries is None:
                if not approved:
                    stop(f"{_display(str(src))}: {_TOO_MANY}")
                entries = []
            for relative, link in entries:
                target = _under(written, relative)
                judge(target, created=True)
                if link:
                    pointed = os.readlink(_under(src, relative))
                    lands = Path(os.path.realpath(
                        pointed if os.path.isabs(pointed) else target.parent / pointed))
                    # A copy CREATES the link (refused outside the roots too); a move or
                    # rename only relocates an existing one.
                    outside = op_kind == "copy" and not path_within_roots(lands, self.roots)
                    if outside or live_git_hook(lands) or self._is_protected(lands):
                        stop(f"{_display(str(target))} would be a symlink into a protected "
                             "location or outside the allowed folders")
            if overwrite and (written.exists() or written.is_symlink()):
                existing = _tree(written)
                if existing is None and not approved:
                    stop(f"{_display(str(written))}: {_TOO_MANY}")
                for relative, _link in existing or []:
                    judge(_under(written, relative), created=False)
        if op_kind in ("move", "rename", "delete"):
            source = real(src)
            judge(source, created=False)
            removed = _tree(src)
            if removed is None and not approved:
                stop(f"{_display(str(src))}: {_TOO_MANY}")
            for relative, _link in removed or []:
                judge(_under(source, relative), created=False)

    def _strip_protected_exec_bits(self, destination: Path) -> None:
        """Ruling 81a: no exec bit on any protected path at or under ``destination``
        (a copy or move keeps the source's mode); other files keep theirs."""
        targets = [destination]
        if destination.is_dir() and not destination.is_symlink():
            for folder, _directories, names in os.walk(destination, followlinks=False):
                targets.extend(Path(folder) / name for name in names)
        for target in targets:
            if not target.is_dir() and self._is_protected(target):
                _protected.strip_exec_bits(target)

    def apply(
        self, arguments: Mapping[str, Any], *, approved_digest: str | None,
        approved_owner_auth: bool = False,
    ) -> dict[str, Any]:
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
        plan = self.store.get_plan(plan_id) or {}
        ops = plan.get("ops", [])
        for op in ops:
            if op.get("dest") and live_git_hook(self.path(str(op["dest"]), exists=False)):
                raise ValueError(LIVE_HOOK_REFUSAL.format(path=op["dest"]))
        # Checked again right before running: the trees may have changed since the card.
        protected_now, refusals = self.assess(ops)
        if refusals:
            raise ValueError(refusals[0])
        if protected_now and not approved_owner_auth:
            raise ValueError(
                "This plan now changes a protected location, which needs the owner's Touch "
                "ID; propose it again so the owner sees the new card"
            )
        destinations: list[Path] = []
        for op in ops:
            if op.get("dest"):
                requested = self.path(str(op["dest"]), exists=False)
                destinations.append(requested)
                try:
                    written, _ = self.engine._resolve_destination_with_policy(
                        destination=requested,
                        overwrite_policy=str(op.get("overwrite_policy", "fail")))
                    destinations.append(written)
                except ValueError:
                    pass
        self._approved_owner_auth = approved_owner_auth
        try:
            result = self.engine.execute(
                {
                    "plan_id": plan_id,
                    "verify_after": arguments.get("verify_after", True),
                    "stop_on_error": arguments.get("stop_on_error", False),
                    "idempotency_key": f"files:{plan_id}",
                }
            )
        finally:
            self._approved_owner_auth = False
        # Ruling 81a: never an exec bit on a protected destination (a copy keeps the
        # source's mode), whatever the engine did with the rest of the plan.
        if not isinstance(result, Failure):
            # The paths the engine reports it actually wrote.
            destinations += [Path(str(entry["dest"])) for entry in result.value.get("results", [])
                             if isinstance(entry, Mapping) and entry.get("dest")]
        for destination in dict.fromkeys(destinations):
            self._strip_protected_exec_bits(destination)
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
            # Moving a protected item away is a change there too (the shell's sandbox
            # denies renaming it), and undo would later put content back in its place.
            self._refuse_protected(source)
        else:
            source = self.path(str(arguments["path"]), exists=action != "create_folder")
        if action == "create_folder":
            self._refuse_protected(source)
            if source.exists() or not source.parent.is_dir():
                raise ValueError("Folder already exists or its parent is missing")
            self.engine._journal({"phase": "before_mutation", "op": action, "path": str(source)})
            source.mkdir()
            token = self.undo.add(action, source)
            self.engine._journal({"phase": "after_mutation", "op": action, "path": str(source)})
            return {"ok": True, "path": str(source), "undo_token": token}
        self._single_file(source, action)
        if _has_git_component(source):  # Ruling 81a, second addendum
            self._refuse_protected(source)
        if action in ("copy", "rename") and (
            sensitive_read(source, self.home) or sensitive_read(source.resolve(), self.home)
        ):
            raise ValueError(SENSITIVE_DIRECT_REFUSAL.format(path=_display(str(source))))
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
        self._refuse_protected(destination)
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

    def _refuse_protected(self, destination: Path) -> None:
        """Ruling 81a: a direct change (no card) never writes a protected location, nor
        touches anything inside a .git folder (second addendum)."""
        if (live_git_hook(destination) or protected_destination(destination, self.home)
                or _has_git_component(destination)):
            raise ValueError(PROTECTED_DIRECT_REFUSAL.format(path=_display(str(destination))))

    def reverse(self, token: str) -> dict[str, Any]:
        record = self.undo.get(token)
        current = self.item_path(str(record.path))
        if record.original is not None:
            original = self.path(str(record.original), exists=False)
            self._refuse_protected(original)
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
