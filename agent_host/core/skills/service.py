"""The skill service: the owner's settings over the library, and the model's two reads.

Thread-safe: the ``skill`` tool runs in a worker thread while IPC handlers run on the loop.
The audit log only ever gets a skill's name, scope and content hash.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import secrets
import threading
from collections import OrderedDict
from collections.abc import Callable, Mapping
from dataclasses import replace
from typing import Any

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.ports.skills import (
    SkillChangedError, SkillFetcherPort, SkillFileError, SkillImportError, SkillLibraryPort,
    SkillNotFoundError, SkillStatePort,
)
from agent_host.contracts.types.skills import (
    MAX_FILE_BYTES, MAX_SKILL_MD_BYTES, SkillContext, SkillEntry, SkillRecord, SkillScope,
    SkillState, SkillStatus, StagedSkill,
)
from agent_host.core.skills.policy import format_prompt_block, is_visible, status_for, wrap_body

logger = logging.getLogger(__name__)

AuditFn = Callable[[str, dict[str, Any]], None]
CHANGED = ("That skill changed since it was approved; ask the owner to review it in "
           "Settings › Skills.")
STAGE_TTL_MS = 10 * 60 * 1000
MAX_STAGED = 4
SCRIPTS_NOTE = ("Run a skill script with the shell tool, for example: bash '{folder}/scripts/"
                "<file>'. It follows the normal shell rules and approvals.")


class SkillService:
    def __init__(self, library: SkillLibraryPort, state: SkillStatePort, *, clock: Clock,
                 audit: AuditFn | None = None, fetcher: SkillFetcherPort | None = None) -> None:
        self._library, self._store, self._clock, self._audit = library, state, clock, audit
        self._fetcher = fetcher
        self._lock = threading.RLock()
        self._states: dict[str, SkillState] = state.load()
        self._staged: OrderedDict[str, tuple[StagedSkill, int]] = OrderedDict()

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
        self._record_uses([entry for entry, _ in chosen])  # one state write per prompt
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
            entry, _ = self._by_key(key)
            if enabled and entry.status not in (SkillStatus.ENABLED, SkillStatus.DISABLED):
                # Whatever the client sends: only content the owner approved can be switched on.
                raise SkillChangedError("Review and approve this skill before turning it on.")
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
        files, unshown = _file_items({rel: snapshot.blobs.get(rel, b"")
                                      for rel in fresh.meta.files})
        problem = fresh.problem or unshown
        skill_md = next((f["text"] for f in files if f["path"] == "SKILL.md" and f["shown"]), "")
        return {"key": key, "name": fresh.meta.name, "content_hash": fresh.meta.content_hash,
                "skill_md": skill_md, "files": files, "approvable": problem is None,
                "problem": problem}

    # ---- import, export, remove ------------------------------------------------------

    async def import_preview(self, *, zip_data: bytes | None = None,
                             github_url: str | None = None) -> dict[str, Any]:
        """Check and stage an import; nothing is written until ``import_confirm``."""
        if (zip_data is None) == (github_url is None):
            raise SkillImportError("Choose a zip or a GitHub link.")
        if zip_data is not None:
            staged = await asyncio.to_thread(self._library.stage_zip, zip_data)
        elif self._fetcher is None:
            raise SkillImportError("Importing from GitHub isn't available.")
        else:
            staged = await self._fetcher.fetch(str(github_url))
        staging_id = "stage-" + secrets.token_hex(12)
        with self._lock:
            self._purge_staged()
            self._staged[staging_id] = (staged, self._clock.monotonic_ms())
            while len(self._staged) > MAX_STAGED:
                self._staged.popitem(last=False)
        files, problem = _file_items(staged.files)
        replaces = any(entry.meta.scope is SkillScope.GLOBAL and entry.meta.name == staged.name
                       for entry in self.entries())
        return {"staging_id": staging_id, "name": staged.name,
                "description": staged.frontmatter.description,
                "modes": [mode.value for mode in staged.frontmatter.modes],
                "source": staged.source, "files": files,
                "skill_md": staged.files["SKILL.md"].decode("utf-8", errors="replace"),
                "replaces": replaces, "approvable": problem is None, "problem": problem}

    def import_confirm(self, staging_id: str, replace: bool = False) -> SkillEntry:
        """Install exactly the previewed bytes; the owner saw them, so their hash is approved."""
        with self._lock:
            self._purge_staged()
            item = self._staged.pop(staging_id, None)
        if item is None:
            raise SkillImportError("That import expired; start it again.")
        staged = item[0]
        _, problem = _file_items(staged.files)
        if problem is not None:  # an approval covers only what the owner could see
            raise SkillImportError(problem)
        try:
            meta = self._library.install(staged, replace=replace)
        except SkillImportError:
            with self._lock:  # keep it so the owner can retry with Replace
                self._staged[staging_id] = item
            raise
        with self._lock:
            self._save(meta.key, SkillState(enabled=True, approved_hash=meta.content_hash,
                                            source=staged.source))
            entry = self._by_key(meta.key)[0]
        self._emit("skill.imported", entry)
        return entry

    def export(self, key: str) -> tuple[str, bytes]:
        entry, _ = self._by_key(key)
        return f"{entry.meta.name}.zip", self._library.export_zip(entry.meta)

    def remove(self, key: str) -> None:
        entry, _ = self._by_key(key)
        if entry.meta.scope is not SkillScope.GLOBAL:
            raise SkillImportError("Project skills live in their folder; remove them there.")
        self._library.trash(entry.meta)
        self.forget(key)
        self._emit("skill.removed", entry)

    def _purge_staged(self) -> None:
        now = self._clock.monotonic_ms()
        for staging_id in [s for s, (_, at) in self._staged.items() if now - at > STAGE_TTL_MS]:
            del self._staged[staging_id]

    def decide(self, key: str, content_hash: str, approve: bool) -> SkillEntry:
        with self._lock:
            entry, record = self._by_key(key)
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
        self._record_uses([entry])

    def _record_uses(self, entries: list[SkillEntry]) -> None:
        if not entries:
            return
        now = self._clock.wall_ms()
        with self._lock:
            for entry in entries:
                state = self._states.get(entry.meta.key) or SkillState()
                self._states[entry.meta.key] = replace(state, uses=state.uses + 1,
                                                       last_used_ms=now)
            self._write()
        for entry in entries:
            self._emit("skill.loaded", entry)

    def _save(self, key: str, state: SkillState) -> None:
        self._states[key] = state
        self._write()

    def _write(self) -> None:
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


def _file_items(blobs: Mapping[str, bytes]) -> tuple[list[dict[str, Any]], str | None]:
    """Each file as text, or not shown with why; the first unshown file blocks approval."""
    items: list[dict[str, Any]] = []
    problem: str | None = None
    for rel in sorted(blobs):
        data = blobs[rel]
        item: dict[str, Any] = {"path": rel, "text": None, "shown": False, "note": None}
        if len(data) > MAX_FILE_BYTES:
            item["note"] = f"Too large to show ({len(data) // 1024} KB)"
        else:
            try:
                item.update(text=data.decode("utf-8"), shown=True)
            except UnicodeDecodeError:
                item["note"] = f"Not text ({len(data)} bytes)"
        if not item["shown"] and problem is None:  # fail closed, whatever the path
            problem = f"{rel} can't be shown, so this skill can't be approved."
        items.append(item)
    return items, problem


__all__ = ["CHANGED", "SkillService", "SkillStatus"]
