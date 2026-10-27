"""The skill service: the owner's settings over the library, and the model's two reads.

Thread-safe: the ``skill`` tool runs in a worker thread while IPC handlers run on the loop.
The audit log only ever gets a skill's name, scope and content hash.
"""

from __future__ import annotations

import hashlib
import logging
import threading
from collections.abc import Callable
from dataclasses import replace
from typing import Any

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.skills import (
    SkillChangedError, SkillFileError, SkillLibraryPort, SkillNotFoundError, SkillStatePort,
)
from agent_host.contracts.types.skills import (
    MAX_FILE_BYTES, MAX_SKILL_MD_BYTES, SkillContext, SkillEntry, SkillRecord, SkillScope,
    SkillState, SkillStatus,
)
from agent_host.core.skills.policy import format_prompt_block, is_visible, status_for, wrap_body

logger = logging.getLogger(__name__)

AuditFn = Callable[[str, dict[str, Any]], None]
CHANGED = ("That skill changed since it was approved; ask the owner to review it in "
           "Settings › Skills.")
SCRIPTS_NOTE = ("Run a skill script with the shell tool, for example: bash '{folder}/scripts/"
                "<file>'. It follows the normal shell rules and approvals.")


class SkillService:
    def __init__(self, library: SkillLibraryPort, state: SkillStatePort, *, clock: Clock,
                 audit: AuditFn | None = None) -> None:
        self._library, self._store, self._clock, self._audit = library, state, clock, audit
        self._lock = threading.RLock()
        self._states: dict[str, SkillState] = state.load()

    # ---- listing --------------------------------------------------------------------

    def _entry(self, record: SkillRecord) -> SkillEntry:
        state = self._states.get(record.meta.key) or SkillState()
        status = status_for(record, state)
        meta = replace(record.meta, source=state.source) if state.source else record.meta
        return SkillEntry(meta=meta, status=status, problem=record.problem,
                          enabled=state.enabled is not False, workspaces=dict(state.workspaces),
                          uses=state.uses, last_used_ms=state.last_used_ms)

    def _pairs(self) -> list[tuple[SkillEntry, SkillRecord]]:
        with self._lock:
            return [(self._entry(record), record) for record in self._library.records()]

    def entries(self) -> list[SkillEntry]:
        return [entry for entry, _ in self._pairs()]

    def _visible(self, name: str, context: SkillContext) -> tuple[SkillEntry, SkillRecord]:
        for entry, record in self._pairs():
            if entry.meta.name == name and is_visible(entry, context):
                return entry, record
        raise SkillNotFoundError(f'No enabled skill named "{name}" in this chat.')

    def _by_key(self, key: str) -> tuple[SkillEntry, SkillRecord]:
        for entry, record in self._pairs():
            if entry.meta.key == key:
                return entry, record
        raise SkillNotFoundError("That skill is no longer in the library.")

    def prompt_block(self, context: SkillContext, attached: tuple[str, ...] = ()) -> str:
        pairs = self._pairs()
        visible = [entry for entry, _ in pairs if is_visible(entry, context)]
        chosen: list[tuple[SkillEntry, str]] = []
        for name in attached:
            match = next(((e, r) for e, r in pairs if e.meta.name == name and is_visible(e, context)),
                         None)
            if match is not None:
                chosen.append((match[0], match[1].body))
                self._record_use(match[0])
        return format_prompt_block(visible, context, chosen)

    # ---- the model's reads ----------------------------------------------------------

    def load(self, name: str, context: SkillContext) -> dict[str, Any]:
        entry, record = self._visible(name, context)
        result: dict[str, Any] = {
            "name": entry.meta.name, "description": entry.meta.description,
            "folder": entry.meta.folder,
            "instructions": wrap_body(entry.meta.name, record.body[:MAX_SKILL_MD_BYTES]),
            "files": list(entry.meta.files),
        }
        if entry.meta.has_scripts:
            result["scripts_note"] = SCRIPTS_NOTE.format(folder=entry.meta.folder)
        self._record_use(entry)
        return result

    def read_file(self, name: str, rel: str, context: SkillContext) -> dict[str, Any]:
        entry, record = self._visible(name, context)
        if rel not in entry.meta.files:
            raise SkillFileError("Use a path from the skill's file list.")
        data = self._library.read_file(entry.meta, rel)
        if hashlib.sha256(data).hexdigest() != record.file_digests.get(rel):
            # Stale scan or a swapped file: only bytes that match a fresh, still-allowed scan
            # are returned (a project skill that changed is back to "needs review").
            fresh = self._library.rescan(entry.meta)
            with self._lock:
                fresh_entry = self._entry(fresh) if fresh is not None else None
            if (fresh is None or fresh_entry is None or not is_visible(fresh_entry, context)
                    or hashlib.sha256(data).hexdigest() != fresh.file_digests.get(rel)):
                raise SkillChangedError(CHANGED)
        try:
            text = data.decode("utf-8")
        except UnicodeDecodeError:
            raise SkillFileError(f"{rel} isn't a text file.") from None
        self._emit("skill.file_read", entry)
        return {"name": entry.meta.name, "path": rel, "text": text}

    # ---- the owner's settings -------------------------------------------------------

    def set_enabled(self, key: str, enabled: bool, workspace_id: str | None = None) -> SkillEntry:
        with self._lock:
            self._by_key(key)
            state = self._states.get(key) or SkillState()
            if workspace_id is None:
                state = replace(state, enabled=enabled)
            else:
                state = replace(state, workspaces={**state.workspaces, workspace_id: enabled})
            self._save(key, state)
            return self._by_key(key)[0]

    def review(self, key: str) -> dict[str, Any]:
        """Everything an approval would cover, built from the exact bytes the scan hashed (no
        second read to race): each file as text, or marked not shown with why. A skill with
        any file that can't be shown is not approvable: nothing is approved unseen."""
        _, record = self._by_key(key)
        snapshot = self._library.snapshot(record.meta)
        if snapshot is None:
            raise SkillNotFoundError("That skill is no longer in the library.")
        fresh = snapshot.record
        files: list[dict[str, Any]] = []
        problem = fresh.problem
        skill_md = ""
        for rel in fresh.meta.files:
            data = snapshot.blobs.get(rel, b"")
            item: dict[str, Any] = {"path": rel, "text": None, "shown": False, "note": None}
            if len(data) > MAX_FILE_BYTES:
                item["note"] = f"Too large to show ({len(data) // 1024} KB)"
            else:
                try:
                    item.update(text=data.decode("utf-8"), shown=True)
                except UnicodeDecodeError:
                    item["note"] = f"Not text ({len(data)} bytes)"
            if rel == "SKILL.md" and item["shown"]:
                skill_md = item["text"]
            if not item["shown"] and problem is None:  # fail closed, whatever the path
                problem = f"{rel} can't be shown, so this skill can't be approved."
            files.append(item)
        return {"key": key, "name": fresh.meta.name, "content_hash": fresh.meta.content_hash,
                "skill_md": skill_md, "files": files, "approvable": problem is None,
                "problem": problem}

    def decide(self, key: str, content_hash: str, approve: bool) -> SkillEntry:
        with self._lock:
            entry, record = self._by_key(key)
            if record.meta.scope is not SkillScope.PROJECT:
                raise ValueError("Only project skills need approval.")
            if approve:
                review = self.review(key)
                if review["content_hash"] != content_hash:
                    raise SkillChangedError(
                        "The skill changed since you reviewed it; review it again.")
                if not review["approvable"]:
                    raise SkillChangedError(str(review["problem"]))
            elif record.meta.content_hash != content_hash:
                raise SkillChangedError("The skill changed since you reviewed it; review it again.")
            state = self._states.get(key) or SkillState()
            state = (replace(state, approved_hash=content_hash, denied_hash=None) if approve
                     else replace(state, approved_hash=None, denied_hash=content_hash))
            self._save(key, state)
            self._emit("skill.approved" if approve else "skill.denied", entry)
            return self._by_key(key)[0]

    def set_source(self, key: str, source: str) -> None:
        with self._lock:
            self._save(key, replace(self._states.get(key) or SkillState(), source=source))

    def forget(self, key: str) -> None:
        with self._lock:
            if self._states.pop(key, None) is not None:
                self._store.save(self._states)

    # ---- helpers --------------------------------------------------------------------

    def _record_use(self, entry: SkillEntry) -> None:
        with self._lock:
            state = self._states.get(entry.meta.key) or SkillState()
            self._save(entry.meta.key, replace(state, uses=state.uses + 1,
                                               last_used_ms=self._clock.wall_ms()))
        self._emit("skill.loaded", entry)

    def _save(self, key: str, state: SkillState) -> None:
        self._states[key] = state
        try:
            self._store.save(self._states)
        except OSError as exc:
            logger.warning("Skill state not saved (%s)", type(exc).__name__)

    def _emit(self, event: str, entry: SkillEntry) -> None:
        if self._audit is None:
            return
        try:
            self._audit(event, {"name": entry.meta.name, "scope": entry.meta.scope.value,
                                "content_hash": entry.meta.content_hash})
        except Exception as exc:  # audit failure never breaks a read
            logger.warning("Skill audit failed (%s)", type(exc).__name__)


__all__ = ["CHANGED", "SkillService", "SkillStatus"]
