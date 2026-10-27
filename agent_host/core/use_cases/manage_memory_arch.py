"""UI-only IPC of the memory and execution architecture (Session 7).

``context.manifest {request_id}``: what a prompt's context held, by reason, what was left out
and why, and whether coverage was complete (counts and labels only; never the context text).
Replies are ``{"content": <JSON string>}``; errors carry ``data.reason``.
Wire: ``docs/memory-architecture/protocol.md``.
"""

from __future__ import annotations

import json
from collections.abc import Awaitable, Callable, Mapping
from typing import Any, Final

from agent_host.contracts.types.ipc_errors import RequestRefused, reason_error, refusal_error
from agent_host.contracts.types.ipc_messages import ResultMessage
from agent_host.core.knowledge.manifests import ManifestLog, manifest_wire

Handler = Callable[[Any, Any], Awaitable[None]]
_MAX_REQUEST_ID: Final = 160


class MemoryArchUseCases:
    def __init__(self, *, manifests: ManifestLog | None, flags: Any = None,
                 on_flag: Callable[[str, bool], None] | None = None,
                 compact_running: Callable[[str], bool] | None = None,
                 fresh_window: Callable[[str], bool] | None = None,
                 knowledge: Any = None,
                 session_title: Callable[[str], str] | None = None,
                 projects: Callable[[], list[tuple[str, str]]] | None = None,
                 usage_journal: Any = None) -> None:
        self._manifests = manifests
        self._usage_journal = usage_journal
        self._knowledge, self._session_title = knowledge, session_title
        self._projects = projects
        self._flags, self._on_flag = flags, on_flag
        self._compact_running, self._fresh_window = compact_running, fresh_window

    def handlers(self) -> dict[str, Handler]:
        table: dict[str, Callable[[Mapping[str, Any]], Awaitable[Any]]] = {
            "context.manifest": self._context_manifest}
        if self._flags is not None:
            table.update({"arch.flags": self._arch_flags, "arch.flags_set": self._arch_flags_set})
        if self._compact_running is not None or self._fresh_window is not None:
            table["context.compact"] = self._context_compact
        if self._knowledge is not None:
            table.update({"knowledge.list": self._knowledge_list,
                          "knowledge.history": self._knowledge_history,
                          "knowledge.forget": self._knowledge_forget,
                          "knowledge.undo_forget": self._knowledge_undo_forget,
                          "knowledge.correct": self._knowledge_correct,
                          "knowledge.make_preference": self._knowledge_make_preference,
                          "knowledge.remember": self._knowledge_remember})
        if self._usage_journal is not None:
            table["arch.run_usage"] = self._run_usage
        return {name: self._wrap(method) for name, method in table.items()}

    async def _context_compact(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """Compact Now: a running task (``request_id`` or ``run_id``) stores its finished results
        at its next step; an idle chat (``session_id``) starts a fresh window from its next
        message. Nothing is deleted: archived results and earlier messages stay reachable."""
        import asyncio

        target = params.get("request_id") or params.get("run_id")
        session_id = params.get("session_id")
        if isinstance(target, str) and 0 < len(target) <= _MAX_REQUEST_ID:
            if self._compact_running is None:
                raise RequestRefused("store_unavailable", "Compaction is unavailable.")
            if self._flags is not None and not self._flags.enabled("adaptive_compaction"):
                raise RequestRefused("capability_missing", "Compaction is turned off right now.")
            if not self._compact_running(target):
                raise RequestRefused("not_in_flight", "That task isn't running right now.")
            return {"scheduled": True, "where": "running",
                    "note": "At its next step, this task stores its finished results and keeps "
                            "going. It can read any of them back."}
        if isinstance(session_id, str) and 0 < len(session_id) <= 128:
            if self._fresh_window is None:
                raise RequestRefused("store_unavailable", "Compaction is unavailable.")
            if not await asyncio.to_thread(self._fresh_window, session_id):
                raise RequestRefused("not_found", "That chat has nothing to compact yet.")
            return {"scheduled": True, "where": "chat",
                    "note": "From your next message, this chat starts a fresh context. Earlier "
                            "messages stay in the chat and are still found when they matter."}
        raise ValueError("give request_id or run_id (a running task) or session_id (a chat)")

    async def _run_usage(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """A run's usage for its inspector (spec §21.2), from the per-call journal."""
        import asyncio

        from agent_host.contracts.types.runs import is_run_id
        from agent_host.core.accounting.usage_journal import run_usage_wire

        run_id = params.get("run_id")
        if not is_run_id(run_id):
            raise ValueError("run_id must be a run id (run- and 32 hex digits)")
        await self._usage_journal.flush()          # the last second's calls too
        entries = await asyncio.to_thread(self._usage_journal.entries, run_id=run_id,
                                          limit=100_000)
        return run_usage_wire(str(run_id), entries)

    # -- the memory inspector (M10, spec §20.2 / §21.1) ---------------------------------------

    def _scopes(self, params: Mapping[str, Any]) -> tuple[str, tuple[str, ...]]:
        from agent_host.contracts.types.memory_arch import readable_scopes

        scope = params.get("scope", "general")
        if not isinstance(scope, str):
            raise ValueError("scope must be 'general' or 'project:<id>'")
        return scope, readable_scopes(scope)     # raises ValueError for anything else

    @staticmethod
    def _id(params: Mapping[str, Any]) -> str:
        record_id = params.get("id")
        if not isinstance(record_id, str) or not 0 < len(record_id) <= 128:
            raise ValueError("id (1-128 characters) is required")
        return record_id

    def _project_list(self) -> list[tuple[str, str]]:
        if self._projects is None:
            return []
        try:
            return [(str(pid), str(name)) for pid, name in self._projects()]
        except Exception:
            return []

    def _wire(self, record: Any, text: str | None,
              names: Mapping[str, str] | None = None) -> dict[str, Any]:
        from agent_host.contracts.types.memory_arch import PREFERENCE_TRUST, RecordState

        if names is None:
            names = dict(self._project_list())
        project_id = record.scope[len("project:"):] if record.scope.startswith("project:") else ""

        session_id = record.provenance.session_id
        title = ""
        if session_id and self._session_title is not None:
            try:
                title = self._session_title(session_id) or ""
            except Exception:
                title = ""
        wire: dict[str, Any] = {
            "id": record.record_id, "kind": record.kind.value, "scope": record.scope,
            "trust": record.trust.value, "owner_stated": record.trust in PREFERENCE_TRUST,
            "state": record.state.value.lower(),
            "text": (text or "")[:4_000], "text_available": text is not None,
            "source": {"origin": record.provenance.origin, "session_id": session_id,
                       "session_title": title[:200], "message_id": record.provenance.message_id},
            "created_ms": record.created_ms, "updated_ms": record.updated_ms,
            "superseded_by": record.superseded_by or "",
            # Memory is private per project (Session 4): every record says whose it is.
            "project": {"id": project_id, "name": names.get(project_id, "") if project_id else ""},
        }
        if record.state == RecordState.FORGOTTEN and record.valid_until_ms is not None:
            wire["undo_until_ms"] = record.valid_until_ms
        return wire

    async def _knowledge_list(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """One scope, or ``scope: "all"``: general and every project, each record once and
        labelled with its project (the app's inspector)."""
        import asyncio

        include = params.get("include_inactive", False) is True
        everything = params.get("scope") == "all"
        scope, _ = ("all", ()) if everything else self._scopes(params)

        def read() -> tuple[list[tuple[str, str]], list[dict[str, Any]]]:
            projects = self._project_list()
            names = dict(projects)
            wanted = (["general", *(f"project:{pid}" for pid, _ in projects)] if everything
                      else [scope])
            out: list[dict[str, Any]] = []
            seen: set[str] = set()
            for each in wanted:
                self._knowledge.purge_expired(scopes=(each,))   # forgotten past its undo window
                for view in self._knowledge.listing(scope=each, include_inactive=include):
                    if view.record.record_id in seen or (everything and view.record.scope != each):
                        continue
                    seen.add(view.record.record_id)
                    out.append(self._wire(view.record, view.text, names))
            return projects, out

        projects, records = await asyncio.to_thread(read)
        return {"scope": scope, "records": records,
                "projects": [{"id": pid, "name": name} for pid, name in projects]}

    async def _knowledge_history(self, params: Mapping[str, Any]) -> dict[str, Any]:
        import asyncio

        _, scopes = self._scopes(params)
        record_id = self._id(params)

        def read() -> list[dict[str, Any]]:
            try:
                chain = self._knowledge.history(record_id, scopes=scopes)
            except LookupError:
                raise RequestRefused("not_found", "That memory isn't here.") from None
            return [self._wire(r, self._knowledge.view(r.record_id, scopes=scopes).text)
                    for r in chain]

        return {"versions": await asyncio.to_thread(read)}

    async def _knowledge_change(self, params: Mapping[str, Any],
                                change: Callable[[str, tuple[str, ...]], Any]) -> Any:
        import asyncio

        _, scopes = self._scopes(params)
        record_id = self._id(params)
        try:
            return await asyncio.to_thread(change, record_id, scopes)
        except LookupError:
            raise RequestRefused("not_found", "That memory isn't here.") from None

    def _view_wire(self, record_id: str, scopes: tuple[str, ...]) -> dict[str, Any]:
        view = self._knowledge.view(record_id, scopes=scopes)
        return self._wire(view.record, view.text)

    async def _knowledge_forget(self, params: Mapping[str, Any]) -> dict[str, Any]:
        def change(record_id: str, scopes: tuple[str, ...]) -> dict[str, Any]:
            self._knowledge.forget(record_id, scopes=scopes)
            wire = self._view_wire(record_id, scopes)
            return {"record": wire, "undo_until_ms": wire.get("undo_until_ms")}
        return await self._knowledge_change(params, change)

    async def _knowledge_undo_forget(self, params: Mapping[str, Any]) -> dict[str, Any]:
        def change(record_id: str, scopes: tuple[str, ...]) -> dict[str, Any]:
            if not self._knowledge.undo_forget(record_id, scopes=scopes):
                raise RequestRefused("expired", "It's too late to undo: that memory is gone.")
            return {"record": self._view_wire(record_id, scopes)}
        return await self._knowledge_change(params, change)

    async def _knowledge_correct(self, params: Mapping[str, Any]) -> dict[str, Any]:
        text = params.get("text")
        if not isinstance(text, str) or not text.strip():
            raise ValueError("text (the corrected memory) is required")

        def change(record_id: str, scopes: tuple[str, ...]) -> dict[str, Any]:
            record = self._knowledge.correct(record_id, text, scopes=scopes)
            return {"record": self._view_wire(record.record_id, scopes),
                    "superseded": record_id}
        return await self._knowledge_change(params, change)

    async def _knowledge_make_preference(self, params: Mapping[str, Any]) -> dict[str, Any]:
        def change(record_id: str, scopes: tuple[str, ...]) -> dict[str, Any]:
            record = self._knowledge.promote_to_preference(record_id, scopes=scopes)
            return {"record": self._view_wire(record.record_id, scopes),
                    "superseded": record_id}
        return await self._knowledge_change(params, change)

    async def _knowledge_remember(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """The owner states a preference or a fact in their own words."""
        import asyncio

        from agent_host.contracts.types.memory_arch import Provenance, RecordKind, TrustClass

        scope, scopes = self._scopes(params)
        text = params.get("text")
        kind = {"preference": RecordKind.OWNER_PREFERENCE,
                "fact": RecordKind.PROJECT_FACT}.get(str(params.get("kind", "preference")))
        if not isinstance(text, str) or not text.strip() or kind is None:
            raise ValueError("text and kind (preference or fact) are required")

        def change() -> dict[str, Any]:
            record = self._knowledge.remember(kind=kind, scope=scope, text=text,
                                              trust=TrustClass.OWNER_STATED,
                                              provenance=Provenance("owner"))
            return {"record": self._view_wire(record.record_id, scopes)}
        return await asyncio.to_thread(change)

    async def _arch_flags(self, params: Mapping[str, Any]) -> dict[str, Any]:
        return {"flags": self._flags.snapshot()}

    async def _arch_flags_set(self, params: Mapping[str, Any]) -> dict[str, Any]:
        """Turning an optimization on or off never changes a permission, so it needs no owner
        authentication; the env can still force any of them off."""
        import asyncio

        name, value = params.get("name"), params.get("enabled")
        if not isinstance(name, str) or not isinstance(value, bool):
            raise ValueError("name (string) and enabled (bool) are required")
        await asyncio.to_thread(self._flags.set, name, value)
        if self._on_flag is not None:
            self._on_flag(name, value)
        return {"flags": self._flags.snapshot()}

    def _wrap(self, method: Callable[[Mapping[str, Any]], Awaitable[Any]]) -> Handler:
        async def handle(request: Any, client: Any) -> None:
            if not getattr(client, "is_local_owner", False):
                # UI-only: a paired device never reads what the agent's context held.
                await client.send(reason_error(request.id, "owner_auth_required",
                                               "Memory is managed in the Mac app.").to_bytes())
                return
            params: Mapping[str, Any] = request.params if isinstance(request.params, Mapping) \
                else {}
            try:
                body = await method(params)
            except RequestRefused as refused:
                await client.send(refusal_error(request.id, refused).to_bytes())
                return
            except ValueError as exc:
                await client.send(reason_error(request.id, "invalid_params",
                                               str(exc)[:200]).to_bytes())
                return
            await client.send(ResultMessage.create(request.id, json.dumps(body)).to_bytes())
        return handle

    async def _context_manifest(self, params: Mapping[str, Any]) -> dict[str, Any]:
        import asyncio

        request_id = params.get("request_id")
        if not isinstance(request_id, str) or not 0 < len(request_id) <= _MAX_REQUEST_ID:
            raise ValueError(f"request_id must be 1-{_MAX_REQUEST_ID} characters")
        if self._manifests is None:
            raise RequestRefused("store_unavailable", "Context records are unavailable.")
        manifest = await asyncio.to_thread(self._manifests.get_any_scope, request_id)
        if manifest is None:
            raise RequestRefused("not_found", "No context record for that request.")
        return {"request_id": request_id, "manifest": manifest_wire(manifest)}
