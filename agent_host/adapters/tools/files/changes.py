"""Reviewed plans and small reversible changes using the established operation engine."""

import copy
import errno
import time
import hashlib
import json
import os
import threading
import unicodedata
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any

from agent_host.adapters.tools._path_security import (
    PathRefused, default_blocked_set, normalize_user_path, path_within_roots,
)
from agent_host.adapters.tools.files import recording
from agent_host.adapters.tools.files.operation_engine import FileOperationEngine, _GuardStop
from agent_host.adapters.tools.files.plan import FilePlanBuilder
from agent_host.adapters.tools.files import protected as _protected
from agent_host.adapters.tools.files.protected import live_git_hook
from agent_host.adapters.tools.files.sensitive import sensitive_read
from agent_host.adapters.tools.files.plan_undo import PlanOp, PlanUndoLedger, UndoEngine, undo_since
from agent_host.adapters.tools.files.undo import UndoStore, fingerprint
from agent_host.contracts.ports.access import current_workspace
from agent_host.contracts.ports.file_undo import ExternalUndo, PlanUndoResult
from agent_host.observability import get_request_context
from agent_host.contracts.types.approval import ApprovalRequest
from agent_host.contracts.types.receipts import UndoActor, UndoReason, UndoSpec
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.result import Failure


#: Ruling 81b (sixth addendum): a card never truncates a value; one longer than this
#: once escaped refuses the op before any card.
CARD_VALUE_MAX = 1024
CARD_VALUE_TOO_LONG = "This path is too long to show for approval; rename or move it first."
_ESCAPED_CATEGORIES = frozenset({"Cc", "Cf", "Zl", "Zp"})


#: Ruling 83i: an owner_auth card shows every protected location it approves (the
#: approval covers exactly that set), so a plan with more than this many is refused
#: before any card.
PROTECTED_CARD_MAX = 10
TOO_MANY_PROTECTED = (
    "This plan changes more than 10 protected locations; split it into smaller plans so "
    "each one can be shown for approval."
)


class CardValueTooLong(ValueError):
    """A value too long to show in full on an approval card."""

    def __init__(self) -> None:
        super().__init__(CARD_VALUE_TOO_LONG)


def _display(value: Any) -> str:
    """THE sanitizer for untrusted text on any `files` card (and in its messages): a
    quoted value in which every control, format (bidi overrides and isolates included,
    zero-width, BOM), line- or paragraph-separator character is shown as visible
    ``\\uXXXX`` text, never hidden or stripped; ``"`` and ``\\`` are escaped. Never
    truncated (the UI wraps); see ``_card_value`` for the length limit on cards."""
    text = "null" if value is None else str(value)
    out = []
    for ch in text:
        if ch in '"\\':
            out.append("\\" + ch)
        elif unicodedata.category(ch) in _ESCAPED_CATEGORIES:
            code = ord(ch)
            out.append(f"\\u{code:04x}" if code <= 0xFFFF else f"\\U{code:08x}")
        else:
            out.append(ch)
    return '"' + "".join(out) + '"' if value is not None else "null"


def _card_value(value: Any) -> str:
    """``_display`` for a value shown on an approval card, in full; a value longer than
    CARD_VALUE_MAX once escaped refuses the op before the card (Ruling 81b, sixth
    addendum)."""
    shown = _display(value)
    if len(shown) > CARD_VALUE_MAX:
        raise CardValueTooLong()
    return shown


# A direct (unapproved) copy is bounded so it cannot fill the disk without review.
DIRECT_COPY_MAX_BYTES = 256 * 1024 * 1024

# Ruling 81a addendum: a folder op's tree is walked (no symlinks followed) to find the
# protected paths it would change or create; a larger tree counts as protected.
PROTECTION_WALK_MAX_ENTRIES = 20_000
# Ruling 81a (fourth addendum): at run time the walk goes further (an ordinary large
# folder still applies); past this the op stops, as nothing can be verified.
RUNTIME_WALK_MAX_ENTRIES = 200_000
SYMLINK_TREE_REFUSAL = (
    "This folder contains symbolic links; use the shell tool to copy it."
)
_TOO_MANY = "too many items to check every path"


def protected_destination(path: Path, home: Path, *, unit_from: int | None = None) -> str | None:
    """Module seam over the shared table (tests swap it)."""
    return _protected.protected_destination(path, home, unit_from=unit_from)


def _tree(root: Path, limit: int | None = None) -> list[tuple[Path, bool]] | None:
    """``root``'s relative entries (``.`` first) with whether each is a symlink, or None
    past the walk bound. Symlinks are listed, never followed."""
    bound = PROTECTION_WALK_MAX_ENTRIES if limit is None else limit
    entries = [(Path("."), root.is_symlink())]
    if not root.is_dir() or root.is_symlink():
        return entries
    for folder, directories, names in os.walk(root, followlinks=False):
        base = Path(folder)
        for name in directories + names:
            entries.append(((base / name).relative_to(root), (base / name).is_symlink()))
            if len(entries) > bound:
                return None
    return entries


def _key(path: Path) -> str:
    """How a resolved protected path is compared with the ones the card showed: as APFS
    compares names (case-folded, either Unicode normalization), so the kernel's spelling
    of a path matches the one on the card."""
    return _protected.fold(unicodedata.normalize("NFC", str(path)))


def _has_git_component(path: Path) -> bool:
    return any(_protected.fold(part) == ".git" for part in path.parts)


def _under(root: Path, relative: Path) -> Path:
    return root if relative == Path(".") else root / relative


def _is_dir(path: Path) -> bool:
    """A real folder (never through a symlink); False for anything missing."""
    return path.is_dir() and not path.is_symlink()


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
        blocked: BlockedSet | None = None,
        undo_access: Callable[[str | None, Sequence[str]], UndoReason | None],
    ):
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self.roots = tuple(roots)
        self.home = (home if home is not None else Path.home()).expanduser().resolve()
        self.store = plan_store
        self.builder = FilePlanBuilder(plan_store=self.store, allowed_roots=roots,
                                       blocked=self._blocked)
        self.engine = FileOperationEngine(
            plan_store=self.store, allowed_roots=roots, operation_journal=operation_journal,
            blocked=self._blocked,
        )
        self.undo = UndoStore()
        # An approved plan's ops, captured as they land, for an owner's undo (a rewind).
        self.plan_undo = PlanUndoLedger()
        self.undo_access = undo_access
        self.active_undo: UndoSpec | None = None  # only under the mutation lock
        self.undo_engine = UndoEngine(self)
        # Ruling 81a (third addendum): the engine asks before every single mutation.
        self._approved_paths: frozenset[str] = frozenset()
        self.engine._write_guard = self._runtime_guard
        self.engine._entry_guard = self._runtime_entry_guard
        self.lock = threading.RLock()
        self.snapshots: dict[str, dict[Path, tuple | None]] = {}
        self.completed: dict[str, dict[str, Any]] = {}

    def path(self, raw: str, *, exists: bool = True) -> Path:
        result = normalize_user_path(raw, allowed_roots=self.roots, must_exist=exists,
                                     blocked=self._blocked)
        if isinstance(result, Failure):
            raise PathRefused(result.error)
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
                self.engine._check_blocked_tree(source)
                snapshot[source] = fingerprint(source)
                if op.get("dest"):
                    destination = self.path(op["dest"], exists=False)
                    self.engine._check_blocked_tree(destination)
                    if destination == source or destination.is_relative_to(source):
                        raise ValueError("Destination cannot be the source or inside it")
                    if live_git_hook(destination, directory=_is_dir(source)):
                        raise ValueError(LIVE_HOOK_REFUSAL.format(path=destination))
                    snapshot[destination] = fingerprint(destination)
            protected_now, refusals, _paths, _notes = self.assess(proposed["ops"])
            if refusals:
                raise ValueError(refusals[0])
            if len(protected_now) > PROTECTED_CARD_MAX:
                raise ValueError(TOO_MANY_PROTECTED)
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
            source = _card_value(op["src"])
            destination = _card_value(op.get("dest"))
            if op["op"] == "delete":
                lines.append(f"DELETE {source} → Trash")
            else:
                policy = op.get("overwrite_policy", "fail")
                lines.append(f"{op['op'].upper()} {source} → {destination} (conflict: {policy})")
        return lines

    def review(self, plan_id: str) -> tuple[str, ApprovalRequest]:
        digest, request, _paths = self.review_with_paths(plan_id)
        return digest, request

    def review_with_paths(self, plan_id: str) -> tuple[str, ApprovalRequest, frozenset[str]]:
        """The card, plus the exact resolved protected paths it shows (Ruling 81a, fourth
        addendum: an approval covers those paths and no others)."""
        with self.lock:
            plan = self.store.get_plan(plan_id)
            if plan is None:
                raise ValueError("Unknown or expired plan_id")
            digest = hashlib.sha256(json.dumps(plan, sort_keys=True).encode()).hexdigest()
            protected, _refusals, paths, notes = self.assess(plan["ops"])
            if len(protected) > PROTECTED_CARD_MAX:
                raise ValueError(TOO_MANY_PROTECTED)  # Ruling 83i: never a partial card
            reasons = ["Apply the exact reviewed file-operation plan", *notes]
            reasons += [f"Changes a protected location: {_card_value(item)}"
                        for item in protected]
            secrets = self.sensitive_sources(plan["ops"])
            reasons += [f"Copies or moves a file that may hold secrets: {_card_value(item)}"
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
            return digest, request, paths

    def _entry_protected(self, root: Path, relative: Path, *, directory: bool,
                         target: Path | None = None, unit: bool = True) -> bool:
        """Ruling 83c: ``root/relative`` (``target``, when the caller has it), an entry
        of a tree an op writes or removes whole (``root`` its top), needs the card's
        Touch ID. A git folder inside the tree is a repo travelling with its work tree,
        so its internals are ordinary except a live hook; a git folder at or above
        ``root`` keeps the full git rule. ``unit=False`` (Ruling 83f: an existing tree an
        overwrite replaces) applies the full git rule everywhere."""
        target = _under(root, relative) if target is None else target
        if live_git_hook(target, directory=directory):
            return True
        unit_from = len(_protected.fold_parts(root)) if unit else None
        return bool(protected_destination(target, self.home, unit_from=unit_from))

    @staticmethod
    def _planted_hook(root: Path, relative: Path, *, directory: bool,
                      target: Path | None = None) -> bool:
        """Ruling 83c: writing ``root/relative`` would make a live hook that isn't
        travelling with its own repo (a new hook, or one moved into another git folder):
        always refused."""
        target = _under(root, relative) if target is None else target
        return (live_git_hook(target, directory=directory)
                and not _protected.hook_in_unit(root, relative))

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
                found.append(f"{source} ({_TOO_MANY})")
                continue
            for relative, _link in entries:
                target = _under(source, relative)
                if sensitive_read(target, self.home):
                    text = str(target)
                    if text not in found:
                        found.append(text)
        return found

    def assess(
        self, ops: Sequence[Mapping[str, Any]]
    ) -> tuple[list[str], list[str], frozenset[str], list[str]]:
        """Ruling 81a (all addenda): ``(protected, refusals, paths, notes)`` for a plan.
        This only picks the card tier; the engine's run-time guard is the boundary.
        ``notes`` are extra card lines: the active git hooks the plan creates or moves
        (Ruling 83g) and the repos whose git settings it replaces (Ruling 83f).

        Walked without following symlinks, bounded (past the bound = protected):
        - every path the op creates, ``<dest>/<each entry of the source tree>``, at the
          requested dest AND at the path the conflict policy would really write;
        - for move/rename/delete, every path it removes (the source tree);
        - for overwrite of an existing dest, every path in the tree it removes.
        ``paths`` holds the resolved protected paths themselves (what an approval of
        this card covers). Ruling 83c: a repo inside the tree moves whole, so only its
        live hooks are protected (``_entry_protected``). A copy, move or rename of a tree
        holding a symlink is refused (files never creates links), as is a write that
        would plant a live git hook (``_planted_hook``) and the ``rename`` policy on a
        protected op.
        """
        protected: list[str] = []
        refusals: list[str] = []
        paths: set[str] = set()
        hooks: dict[str, str] = {}  # key -> hook name, every live hook written
        replaced: list[str] = []  # repos whose git settings an overwrite replaces

        def add(text: str, path: Path | None = None) -> None:
            if text not in protected:
                protected.append(text)
            if path is not None:
                paths.add(_key(path))

        for op in ops:
            before = len(protected)
            kind = str(op.get("op"))
            policy = str(op.get("overwrite_policy", "fail"))
            source = self.path(str(op["src"]), exists=False)
            entries = _tree(source)
            if entries is None:
                add(f"{source} ({_TOO_MANY})")
                entries = [(Path("."), source.is_symlink())]
            if kind in ("copy", "move", "rename") and any(link for _rel, link in entries):
                refusals.append(SYMLINK_TREE_REFUSAL)
            folders = {relative: _is_dir(_under(source, relative)) for relative, _ in entries}
            if kind in ("move", "rename", "delete"):
                for relative, _link in entries:
                    if self._entry_protected(source, relative, directory=folders[relative]):
                        add(str(_under(source, relative)), _under(source, relative))
            if op.get("dest"):
                requested = self.path(str(op["dest"]), exists=False)
                try:
                    written, _conflict = self.engine._resolve_destination_with_policy(
                        destination=requested, overwrite_policy=policy)
                except ValueError:
                    written = requested  # a fail-policy conflict: the op won't run
                for root in dict.fromkeys((requested, written)):
                    self.engine._check_blocked(root)
                    for relative, _link in entries:
                        target = _under(root, relative)
                        # Both roots are normalized above. This card pre-check must
                        # cover future child names; the engine re-resolves before I/O.
                        self.engine._check_blocked_key(target)
                        if self._planted_hook(root, relative, directory=folders[relative]):
                            refusals.append(LIVE_HOOK_REFUSAL.format(path=_display(str(target))))
                        elif self._entry_protected(root, relative, directory=folders[relative]):
                            add(str(target), target)
                            if live_git_hook(target, directory=folders[relative]):
                                hooks[_key(target)] = _protected.fold(target.name)
                if policy == "overwrite" and (requested.exists() or requested.is_symlink()):
                    existing = _tree(requested)
                    if existing is None:
                        add(f"{requested} ({_TOO_MANY})")
                    else:
                        for relative, _link in existing:
                            target = _under(requested, relative)
                            # Ruling 83f: replacing an existing repo's git folder (or
                            # anything in one) needs Touch ID: no unit exemption here.
                            if self._entry_protected(requested, relative, unit=False,
                                                     directory=_is_dir(target)):
                                add(str(target), target)
                            repo = _protected.git_repo_of(target)
                            if repo is not None and str(repo) not in replaced:
                                replaced.append(str(repo))
                if policy == "rename" and len(protected) > before:
                    refusals.append(RENAME_POLICY_REFUSAL)
        notes: list[str] = []
        if hooks:
            names = ", ".join(sorted(hooks.values()))
            count = len(hooks)
            notes.append(f"Includes {count} active git hook{'s' if count != 1 else ''}: "
                         f"{names}")
        notes += [f"Replaces the git settings of {_card_value(repo)}" for repo in replaced]
        return protected, list(dict.fromkeys(refusals)), frozenset(paths), notes

    def _judge(self, root: Path, relative: Path, *, created: bool, directory: bool,
               unit: bool = True) -> None:
        """One entry at run time: ``root/relative`` as it resolves now (``root`` the top
        of the tree the op writes or removes). Raises ``_GuardStop`` for a path outside
        the allowed folders, a planted live hook, or a protected path the approved card
        did not show (Ruling 81a, fourth addendum; Ruling 83c for repos)."""
        path = _under(root, relative)
        if relative == Path(".") and self.active_undo is not None:
            if self.undo_access(self.active_undo.workspace_id, [str(path)]) is not None:
                raise _GuardStop("Workspace access no longer allows this undo")
        self.engine._check_blocked(path)
        if not path_within_roots(path, self.roots):
            raise _GuardStop(f"{_display(str(path))} resolves outside the allowed folders")
        if created and self._planted_hook(root, relative, directory=directory, target=path):
            raise _GuardStop(LIVE_HOOK_REFUSAL.format(path=_display(str(path))))
        if (self._entry_protected(root, relative, directory=directory, target=path,
                                  unit=unit)
                and _key(path) not in self._approved_paths):
            raise _GuardStop(f"{_display(str(path))} is a protected location that the "
                             "approved card did not show")

    def _runtime_guard(self, op_kind: str, src: Path, dest: Path | None,
                       overwrite: bool) -> None:
        """Ruling 81a (third and fourth addenda), the security boundary: right before
        the engine changes anything, judge the paths as they resolve NOW (the parent
        folder realpath'd, the final name not followed), so a link an earlier op or
        another process placed can't redirect a write.

        Raises ``_GuardStop`` (this op and every later op stop) for: a symlink in a
        copy/move/rename source (files never creates links), a symlink at the
        destination, a live git hook, a path outside the allowed folders, a tree too
        large to verify, or a protected path the approved card did not show (an
        approval covers exactly the resolved protected paths on its card). Every entry
        the op then writes is judged again as it is written (``_runtime_entry_guard``).
        """

        def real(path: Path) -> Path:
            return Path(os.path.realpath(path.parent)) / path.name

        def walk(root: Path) -> list[tuple[Path, bool]]:
            entries = _tree(root, RUNTIME_WALK_MAX_ENTRIES)
            if entries is None:
                raise _GuardStop(f"{_display(str(root))}: {_TOO_MANY}")
            return entries or []

        moved = walk(src)
        if op_kind in ("copy", "move", "rename") and any(link for _rel, link in moved):
            raise _GuardStop(SYMLINK_TREE_REFUSAL)
        folders = {relative: _is_dir(_under(src, relative)) for relative, _link in moved}
        if dest is not None:
            written = real(dest)
            if os.path.islink(written) and not overwrite:
                raise _GuardStop(
                    f"{_display(str(written))} is a symlink; files never writes through one")
            for relative, _link in moved:
                self._judge(written, relative, created=True, directory=folders[relative])
            if overwrite and (written.exists() or written.is_symlink()):
                for relative, _link in walk(written):
                    self._judge(written, relative, created=False, unit=False,
                                directory=_is_dir(_under(written, relative)))
        if op_kind in ("move", "rename", "delete"):
            source = real(src)
            for relative, _link in moved:
                self._judge(source, relative, created=False, directory=folders[relative])

    def _runtime_entry_guard(self, op_kind: str, written: Path, removed: Path | None,
                             relative: Path, directory: bool) -> None:
        """Ruling 83d: the engine calls this for every entry inside a tree it copies
        (before writing it) or moves (staged under a hidden name, before the final rename;
        a stop puts it back), with the entry's final path, where a move took it from, and
        its path relative to the op's top folder (``.`` for the top itself). An entry added to the source after the run-time
        walk is judged here like every other."""
        depth = len(relative.parts)
        root = written if depth == 0 else written.parents[depth - 1]
        self._judge(root, relative, created=op_kind != "delete", directory=directory)
        if removed is not None and op_kind in ("move", "rename"):
            origin = removed if depth == 0 else removed.parents[depth - 1]
            self._judge(origin, relative, created=False, directory=directory)

    def _strip_protected_exec_bits(self, destination: Path) -> None:
        """Ruling 81a: no exec bit on any protected path at or under ``destination``
        (a copy or move keeps the source's mode); other files keep theirs. Inside the
        tree, protected is judged as the card judged it (Ruling 83c: a repo's own
        internals other than live hooks are ordinary)."""
        targets = [destination]
        if destination.is_dir() and not destination.is_symlink():
            for folder, _directories, names in os.walk(destination, followlinks=False):
                targets.extend(Path(folder) / name for name in names)
        for target in targets:
            relative = target.relative_to(destination)
            if not _is_dir(target) and self._entry_protected(destination, relative,
                                                             directory=False):
                _protected.strip_exec_bits(target)

    def apply(
        self, arguments: Mapping[str, Any], *, approved_digest: str | None,
        approved_owner_auth: bool = False, approved_paths: frozenset[str] = frozenset(),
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
                recording.record_changed_since_plan(str(path))
                raise ValueError("Files changed after proposal; create and review a new plan")
        plan = self.store.get_plan(plan_id) or {}
        ops = plan.get("ops", [])
        recording.record_planned(len(ops))
        for op in ops:
            if op.get("dest") and live_git_hook(
                self.path(str(op["dest"]), exists=False),
                directory=_is_dir(self.path(str(op["src"]), exists=False)),
            ):
                raise ValueError(LIVE_HOOK_REFUSAL.format(path=op["dest"]))
        # Checked again right before running: the trees may have changed since the card.
        protected_now, refusals, paths_now, _notes = self.assess(ops)
        if refusals:
            raise ValueError(refusals[0])
        if protected_now and (not approved_owner_auth or not paths_now <= approved_paths):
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
        self._approved_paths = approved_paths if approved_owner_auth else frozenset()
        request_id = str(get_request_context().get("request_id") or "")
        observed: set[tuple[int, str]] = set()

        def landed(event: Mapping[str, Any], op: PlanOp) -> None:
            recording.record_landed(plan_id, event, op)
            cause = "overwrite" if event.get("phase") == "after_overwrite_cleanup" else "op"
            observed.add((int(event["index"]), cause))

        self.engine._op_observer = self.plan_undo.observer(plan_id, request_id, landed)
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
            self._approved_paths = frozenset()
            self.engine._op_observer = None
        # Ruling 81a: never an exec bit on a protected destination (a copy keeps the
        # source's mode), whatever the engine did with the rest of the plan. Ruling 83g:
        # except on an op the owner approved with Touch ID, whose card listed every
        # protected path and active hook (stripping broke a moved repo's hooks).
        if not isinstance(result, Failure):
            # The paths the engine reports it actually wrote.
            destinations += [Path(str(entry["dest"])) for entry in result.value.get("results", [])
                             if isinstance(entry, Mapping) and entry.get("dest")]
        if not approved_owner_auth:
            for destination in dict.fromkeys(destinations):
                self._strip_protected_exec_bits(destination)
        if isinstance(result, Failure):
            recording.record_failed_call()
            raise ValueError(result.error.message)
        recording.record_plan_results(result.value.get("results", []), plan_id=plan_id,
                                      plan_ops=ops, now_ms=int(time.time() * 1000), observed=observed)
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
                blocked=self._blocked,
            )
            if isinstance(result, Failure):
                raise PathRefused(result.error)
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
            folder_identity = self.engine.create_folder(source)
            self.engine._journal({"phase": "after_mutation", "op": action, "path": str(source)})
            entry = recording.record_direct(action=action, source=source, destination=source,
                                            now_ms=int(time.time() * 1000), expected_identity=folder_identity)
            token = self.undo.add(action, source, entry=entry, expected_identity=folder_identity)
            return {"ok": True, "path": str(source), "undo_token": token}
        self._single_file(source, action)
        if source.is_symlink() or Path(str(arguments["path"])).expanduser().is_symlink():
            raise ValueError(SYMLINK_TREE_REFUSAL)  # Ruling 81a: files never creates links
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
            identity = self.engine._apply_move_rename(op_kind="rename", **options)
        else:
            identity = self.engine._apply_copy(**options)
        entry = recording.record_direct(action=action, source=source, destination=destination,
                                        now_ms=int(time.time() * 1000), expected_identity=identity)
        token = self.undo.add(action, destination, source if action == "rename" else None,
                              entry=entry, expected_identity=identity)
        return {"ok": True, "path": str(destination), "undo_token": token}

    def _refuse_protected(self, destination: Path) -> None:
        """Ruling 81a: a direct change (no card) never writes a protected location, nor
        touches anything inside a .git folder (second addendum)."""
        if (live_git_hook(destination) or protected_destination(destination, self.home)
                or _has_git_component(destination)):
            raise ValueError(PROTECTED_DIRECT_REFUSAL.format(path=_display(str(destination))))

    def undo_since(self, *, since_ms: int, tokens: Sequence[str], proposed_plans: Sequence[str],
                   request_ids: frozenset[str], now_ms: int,
                   external: Sequence[ExternalUndo] = ()) -> list[PlanUndoResult]:
        """``RewindUndoPort``: an owner's rewind undoes a task's changes, newest first."""
        return undo_since(self, since_ms=since_ms, tokens=tokens, proposed_plans=proposed_plans,
                          request_ids=request_ids, now_ms=now_ms, external=external)

    def reverse(self, token: str, *, by: UndoActor = "model") -> dict[str, Any]:
        pending = self.undo.records.get(token)
        if pending is not None:
            if by == "model" and current_workspace() != pending.spec.workspace_id:
                raise ValueError("This undo token belongs to a different workspace")
            self.engine._check_blocked_tree(pending.path)
            if pending.original is not None:
                self.engine._check_blocked(pending.original)
                self._refuse_protected(pending.original)
        # Preserve the token's one-hour monotonic expiry and its original tree fingerprint.
        record = self.undo.get(token)
        now_ms = int(time.time() * 1000)
        attempt = self.undo_engine.undo(record.spec, now_ms=now_ms, task_id=record.task_id,
                                        op_id=record.op_id)
        if attempt.outcome == "cant_undo":
            if attempt.reason == "changed":
                raise ValueError("Cannot undo: the item changed after the original operation")
            if attempt.reason == "occupied":
                raise ValueError("Cannot undo: original path now contains another item")
            raise ValueError(f"Cannot undo: {attempt.reason}")
        if attempt.outcome == "failed":
            if attempt.failure == "permission":
                raise PermissionError("Cannot undo: permission denied")
            code = errno.ENOSPC if attempt.failure == "disk_full" else errno.EIO
            raise OSError(code, "Cannot undo the file change")
        self.undo.records.pop(token, None)
        if record.recorder is not None and record.op_id:
            record.recorder.mark_undone(record.task_id, record.op_id, by=by,
                                        at_ms=now_ms, trashed_to=attempt.trashed_to)
        if by == "model":
            recording.record_model_undo(record.spec, trashed_to=attempt.trashed_to, now_ms=now_ms)
        return {"ok": True, "undone": record.action}
