"""Artifact dataflow (Session 7, spec §12; ADR-0008).

Artifacts are tables kept in L4 (``ARTIFACT`` evidence, encrypted, in the caller's scope) with a
contract: id, version, content hash, schema, sources, completeness, row count, notes, scope.
The model gets descriptions and exact rows it asks for; exact work (filter, project, join,
aggregate, sort, diff, patch, render) happens in code and yields new artifact versions, so a
large table never has to pass through the model to be recounted or reformatted.

``capture`` turns a large tabular tool result (a CSV/TSV the files tool read) into an artifact
and gives the model its schema, counts, the first rows and the id instead of the whole text.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any, Final

from agent_host.contracts.ports.memory_arch import EvidenceArchivePort
from agent_host.contracts.types.memory_arch import EvidenceKind, readable_scopes
from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.table_ops import Table, TableError

PREVIEW_ROWS: Final = 20
CAPTURE_MIN_ROWS: Final = 50
CAPTURE_MIN_CHARS: Final = 6_000
MAX_INLINE_ROWS: Final = 500       # rows the model may hand in with ``create``
MAX_READ_ROWS: Final = 500


class ArtifactError(ValueError):
    """Unknown artifact, wrong scope or an operation that can't apply."""


@dataclass(frozen=True)
class ArtifactMeta:
    artifact_id: str
    title: str
    columns: tuple[str, ...]
    row_count: int
    complete: bool
    content_hash: str
    scope: str
    version: int = 1
    parent: str = ""
    sources: tuple[str, ...] = ()
    notes: tuple[str, ...] = ()
    made_by: str = ""                # the operation that produced it

    def wire(self) -> dict[str, Any]:
        return {"id": self.artifact_id, "title": self.title, "columns": list(self.columns),
                "rows": self.row_count, "complete": self.complete, "version": self.version,
                "sources": list(self.sources), "notes": list(self.notes),
                "made_by": self.made_by, "scope": self.scope}


def _encode_value(value: Any) -> Any:
    if isinstance(value, Decimal):
        return {"$decimal": str(value)}       # exact, and never expanded to a huge string
    return value


def _decode_value(value: Any) -> Any:
    if isinstance(value, dict) and set(value) == {"$decimal"}:
        return Decimal(value["$decimal"])
    return value


class ArtifactStore:
    """``source_allowed(path)`` is the files tool's current folder rule. A table made from a
    file (or derived from one) is readable only while every source path is still allowed:
    revoked access affects reuse and delivery (spec §3.3)."""

    def __init__(self, archive: EvidenceArchivePort, *,
                 source_allowed: Callable[[str], bool] | None = None) -> None:
        self._archive = archive
        self._source_allowed = source_allowed

    def save(self, table: Table, *, scope: str, title: str, made_by: str,
             parent: ArtifactMeta | None = None, sources: Sequence[str] = ()) -> ArtifactMeta:
        body = {"title": title[:120], "made_by": made_by, "parent": parent.artifact_id
                if parent else "", "version": (parent.version + 1) if parent else 1,
                "sources": list(sources) or (list(parent.sources) if parent else []),
                "columns": list(table.columns), "complete": table.complete,
                "notes": list(table.notes),
                "rows": [[_encode_value(row.get(c)) for c in table.columns]
                         for row in table.rows]}
        data = json.dumps(body, ensure_ascii=False, default=str).encode("utf-8")
        ref = self._archive.put(scope=scope, kind=EvidenceKind.ARTIFACT, data=data,
                                media_type="application/json")
        return self._meta(ref.evidence_id, body, ref.content_hash, scope)

    def load(self, artifact_id: str, *, scope: str) -> tuple[ArtifactMeta, Table]:
        data = self._archive.get(artifact_id, scopes=readable_scopes(scope))
        ref = self._archive.ref(artifact_id)
        if data is None or ref is None or ref.kind != EvidenceKind.ARTIFACT:
            raise ArtifactError("no such artifact here (it may belong to another project or "
                                "have been removed)")
        body = json.loads(data)
        if self._source_allowed is not None:
            # Every source is a file path (only captures set them; derived tables inherit
            # them). Each must still pass the files tool's rule; one that doesn't resolve fails.
            for source in body.get("sources", []):
                if not isinstance(source, str) or not source or \
                        not self._source_allowed(source):
                    raise ArtifactError("this table came from a folder the agent no longer "
                                        "has access to")
        columns = tuple(body["columns"])
        rows = tuple({c: _decode_value(v) for c, v in zip(columns, raw)} for raw in body["rows"])
        table = Table(columns, rows, bool(body["complete"]), tuple(body.get("notes", [])))
        return self._meta(artifact_id, body, ref.content_hash, ref.scope), table

    def read_compacted(self, evidence_id: str, *, scope: str) -> bytes | None:
        """A tool result compaction archived (exact bytes), or None outside ``scope``."""
        ref = self._archive.ref(evidence_id)
        if ref is None or ref.kind != EvidenceKind.COMPACTION_INPUT:
            return None
        return self._archive.get(evidence_id, scopes=readable_scopes(scope))

    def columns_of(self, artifact_id: str, *, scope: str) -> tuple[str, ...] | None:
        try:
            return self.load(artifact_id, scope=scope)[0].columns
        except ArtifactError:
            return None

    @staticmethod
    def _meta(artifact_id: str, body: Mapping[str, Any], content_hash: str,
              scope: str) -> ArtifactMeta:
        return ArtifactMeta(artifact_id=artifact_id, title=str(body.get("title", "")),
                            columns=tuple(body["columns"]), row_count=len(body["rows"]),
                            complete=bool(body["complete"]), content_hash=content_hash,
                            scope=scope, version=int(body.get("version", 1)),
                            parent=str(body.get("parent", "")),
                            sources=tuple(body.get("sources", [])),
                            notes=tuple(body.get("notes", [])),
                            made_by=str(body.get("made_by", "")))


def preview(meta: ArtifactMeta, table: Table, rows: int = PREVIEW_ROWS) -> dict[str, Any]:
    """What the model sees of an artifact: its contract and the first rows, exactly."""
    shown = table.rows[:rows]
    return {"artifact": meta.wire(),
            "first_rows": [{c: ops.cell(r.get(c)) for c in table.columns} for r in shown],
            "more_rows": max(0, table.row_count - len(shown))}


# -- capture of large tabular tool results -------------------------------------------------

# A truncated table read is finished here, through the files tool (``continue_read``: the
# executor's validation and the tool's own checks on every part), so the model gets the whole
# table in one call instead of paging and appending it (integrator, 2026-10-27).
MAX_READ_PARTS: Final = 400
MAX_READ_CHARS: Final = 16_000_000
READ_SECONDS: Final = 60.0
PART_CHARS: Final = 200_000          # the files tool's largest page
TABLE_KINDS: Final = frozenset({"text", "xlsx"})
_INCOMPLETE_NOTE: Final = ("the file continues past what was read: read the rest with files "
                           "read 'next' and add it with artifact append")


def looks_tabular(text: str, *, more: bool = False) -> Table | None:
    """``more``: the read was cut short, so the first part is judged on its own (a narrow
    sheet's first page can be small)."""
    if not more and (len(text) < CAPTURE_MIN_CHARS or text.count("\n") < CAPTURE_MIN_ROWS):
        return None
    first = text.split("\n", 1)[0]
    if not any(sep in first for sep in (",", "\t", ";", "|")):
        return None
    try:
        table = ops.from_text(text)
    except (TableError, Exception):
        return None
    if len(table.columns) < 2 or table.row_count < (20 if more else CAPTURE_MIN_ROWS):
        return None
    ragged = sum(1 for r in table.rows if any(v is None for v in r.values()))
    if ragged > table.row_count // 10:
        return None           # too irregular to treat as a table: leave it as text
    return table


@dataclass
class CaptureResult:
    output: dict[str, Any]
    meta: ArtifactMeta


@dataclass
class _Gathered:
    parts: list[tuple[int, str]]
    next: Mapping[str, Any] | None
    why: str = ""


def _group(kind: str, arguments: Mapping[str, Any]) -> int:
    return int(arguments.get("page", 1) or 1) if kind == "xlsx" else 0


def _gather(kind: str, output: Mapping[str, Any], arguments: Mapping[str, Any],
            continue_read: Callable[[Mapping[str, Any]], Mapping[str, Any]] | None
            ) -> _Gathered:
    """Follow ``next`` until the table ends, a part fails, or a limit is reached."""
    import time

    text = str(output.get("text", ""))
    found = _Gathered([(_group(kind, arguments), text)],
                      output.get("next") if output.get("truncated") else None)
    if output.get("omissions"):
        found.why = str(output.get("message") or "some of it can't be read")
    if continue_read is None or not isinstance(found.next, Mapping):
        return found
    path = arguments.get("path")
    started, chars, lines = time.monotonic(), len(text), text.count("\n")
    asked = {json.dumps(found.next, sort_keys=True, default=str)}
    while isinstance(found.next, Mapping):
        if (len(found.parts) >= MAX_READ_PARTS or chars >= MAX_READ_CHARS
                or lines >= ops.MAX_ROWS or time.monotonic() - started > READ_SECONDS):
            found.why = "the table is larger than one read can take"
            return found
        args = {**found.next, "action": "read", "path": path, "max_chars": PART_CHARS}
        try:
            reply = continue_read(args)
        except Exception:
            reply = {}
        part = reply.get("output") if isinstance(reply, Mapping) else None
        if not (isinstance(reply, Mapping) and reply.get("ok") and isinstance(part, Mapping)
                and part.get("kind") == kind and isinstance(part.get("text"), str)):
            found.why = "a later part of the file couldn't be read"
            return found
        found.parts.append((_group(kind, args), part["text"]))
        chars, lines = chars + len(part["text"]), lines + part["text"].count("\n")
        if part.get("omissions"):
            found.why = str(part.get("message") or "some of it can't be read")
        following = part.get("next") if part.get("truncated") else None
        key = json.dumps(following, sort_keys=True, default=str)
        if isinstance(following, Mapping) and key in asked:
            found.next, found.why = following, "the file didn't read on past one point"
            return found
        asked.add(key)
        found.next = following
    return found


def _trim_tail(text: str, following: Mapping[str, Any] | None
               ) -> tuple[str, Mapping[str, Any] | None]:
    """A text read cut mid-row: keep whole rows and start ``next`` at the cut row."""
    if following is None or text.endswith("\n") or "\n" not in text:
        return text, following
    span, encoding = following.get("byte_range"), following.get("encoding")
    if not (isinstance(span, list) and len(span) == 2 and isinstance(encoding, str)):
        return text, following
    keep, tail = text.rsplit("\n", 1)
    try:
        back = len(tail.encode(encoding))
    except (LookupError, UnicodeError):
        return text, following
    return keep + "\n", {**following, "byte_range": [int(span[0]) - back, span[1]]}


def _table_of(kind: str, found: _Gathered) -> Table | None:
    groups: dict[int, list[str]] = {}
    for group, text in found.parts:
        groups.setdefault(group, []).append(text)
    texts = ["".join(parts) for parts in groups.values()]
    if kind == "text":
        whole, found.next = _trim_tail(texts[0], found.next)
        texts = [whole]
    try:
        table = ops.from_text(texts[0])
        rows = list(table.rows)
        notes = list(table.notes)
        for text in texts[1:]:
            page = ops.from_text(text, columns=table.columns)
            rows.extend(page.rows)
            notes.extend(page.notes)
        complete = found.next is None and not found.why
        if not complete:
            notes.append(_INCOMPLETE_NOTE)
        return Table(table.columns, tuple(rows), complete, tuple(dict.fromkeys(notes)))
    except TableError:
        return None


def capture_read(result: Mapping[str, Any], *, store: ArtifactStore, scope: str,
                 path_label: str, arguments: Mapping[str, Any] | None = None,
                 continue_read: Callable[[Mapping[str, Any]], Mapping[str, Any]] | None = None
                 ) -> CaptureResult | None:
    """For a ``files read`` result whose text is a large table: read the rest of it (when cut
    short and ``continue_read`` is given), keep the whole table as an artifact and give the
    model its contract and first rows instead of the text."""
    output = result.get("output") if isinstance(result.get("output"), Mapping) else result
    if not isinstance(output, Mapping) or output.get("kind") not in TABLE_KINDS:
        return None
    text = output.get("text")
    if not isinstance(text, str):
        return None
    kind = str(output["kind"])
    more = bool(output.get("truncated")) and isinstance(output.get("next"), Mapping)
    if looks_tabular(text, more=more) is None:
        return None
    found = _gather(kind, output, arguments or {}, continue_read)
    table = _table_of(kind, found)
    if table is None:
        return None
    meta = store.save(table, scope=scope, title=path_label[-120:], made_by="files.read",
                      sources=(path_label[:1024],))
    described = {key: value for key, value in output.items()
                 if key not in ("text", "next", "truncated", "pages")}
    described["text"] = ""
    described["truncated"] = not table.complete
    described["read_parts"] = len(found.parts)
    if found.next is not None:
        described["next"] = dict(found.next)
    described["as_table"] = preview(meta, table)
    if table.complete:
        described["note"] = (
            f"This file is a table, kept exactly and completely as artifact {meta.artifact_id} "
            f"({table.row_count} rows). For totals, counts or groups call artifact "
            "action=aggregate with this id, group_by and metrics; for rows use filter or read. "
            "Don't read the file again.")
    else:
        described["note"] = (
            f"This file is a table. Its first {table.row_count} rows are kept exactly as "
            f"artifact {meta.artifact_id}, but {found.why or 'the read was cut short'}. The "
            "file goes on: read the rest with files read and the `next` arguments, then add it "
            "with artifact append, or tell the owner the totals cover only these rows.")
    new = dict(result)
    if "output" in result:
        new["output"] = described
    else:
        new = described
    return CaptureResult(new, meta)


# -- the tool's actions ----------------------------------------------------------------------


@dataclass
class ActionContext:
    scope: str
    run_plan: Callable[[Mapping[str, Any], Mapping[str, Mapping[str, str]] | None, bool],
                       dict[str, Any]] | None = None
    save_note: Callable[[str, str], dict[str, Any]] | None = None
    procedures: Any = None
    extras: dict[str, Any] = field(default_factory=dict)


def run_action(store: ArtifactStore, action: str, args: Mapping[str, Any],
               ctx: ActionContext) -> dict[str, Any]:
    scope = ctx.scope

    def load(key: str = "id") -> tuple[ArtifactMeta, Table]:
        artifact_id = args.get(key)
        if not isinstance(artifact_id, str) or not artifact_id:
            raise ArtifactError(f"{key} is required")
        return store.load(artifact_id, scope=scope)

    def saved(table: Table, made_by: str, parent: ArtifactMeta,
              title: str | None = None, others: Sequence[ArtifactMeta] = ()) -> dict[str, Any]:
        sources = tuple(dict.fromkeys((*parent.sources,
                                       *(s for other in others for s in other.sources))))
        meta = store.save(table, scope=scope, title=title or f"{parent.title} ({made_by})",
                          made_by=made_by, parent=parent, sources=sources)
        return {"ok": True, **preview(meta, table)}

    try:
        if action == "read_archived":
            data = ctx.extras["read_archived"](str(args.get("id", ""))) \
                if "read_archived" in ctx.extras else None
            if data is None:
                raise ArtifactError("no archived result with that id here")
            return {"ok": True, "archived_result": json.loads(data)}
        if action == "describe":
            meta, table = load()
            return {"ok": True, **preview(meta, table)}
        if action == "read":
            meta, table = load()
            count = min(int(args.get("count", 50)), MAX_READ_ROWS)
            part = ops.read_range(table, start=int(args.get("start", 0)), count=count,
                                  columns=list(args.get("columns", [])))
            return {"ok": True, "artifact": meta.wire(), "start": int(args.get("start", 0)),
                    "rows": [{c: ops.cell(r.get(c)) for c in part.columns} for r in part.rows]}
        if action == "create":
            rows = args.get("rows")
            if isinstance(args.get("csv"), str):
                table = ops.from_csv(str(args["csv"]))
            elif isinstance(rows, list):
                table = ops.from_records(rows)
            else:
                raise ArtifactError("create needs rows (a list of objects) or csv text")
            if table.row_count > MAX_INLINE_ROWS:
                raise ArtifactError(f"create takes at most {MAX_INLINE_ROWS} rows")
            meta = store.save(table, scope=scope, title=str(args.get("title", "table")),
                              made_by="create")
            return {"ok": True, **preview(meta, table)}
        if action == "append":
            meta, table = load()
            extra = ops.from_csv(str(args.get("csv", ""))) if args.get("csv") else \
                ops.from_records(args.get("rows") or [])
            if extra.columns and set(extra.columns) != set(table.columns):
                raise ArtifactError("appended rows must have the same columns")
            merged = Table(table.columns, table.rows + extra.rows,
                           complete=bool(args.get("complete", table.complete)),
                           notes=tuple(n for n in table.notes if "continues" not in n))
            return saved(merged, "append", meta, meta.title)
        if action == "filter":
            meta, table = load()
            return saved(ops.exact_filter(table, args.get("where", []),
                                          mode=str(args.get("mode", "all"))), "filter", meta)
        if action == "project":
            meta, table = load()
            out = ops.project(table, list(args.get("columns", table.columns)))
            if args.get("sort"):
                out = ops.sort(out, by=list(args["sort"]))
            if args.get("distinct"):
                out = ops.distinct(out)
            return saved(out, "project", meta)
        if action == "join":
            left_meta, left = load("id")
            right_meta, right = load("other_id")
            return saved(ops.join(left, right, on=list(args.get("on", [])),
                                  how=str(args.get("how", "inner"))), "join", left_meta,
                         others=(right_meta,))
        if action == "aggregate":
            meta, table = load()
            out = ops.aggregate(table, metrics=list(args.get("metrics", [])),
                                group_by=list(args.get("group_by", [])))
            result = saved(out, "aggregate", meta)
            if out.row_count <= 50:
                result["result_rows"] = result.pop("first_rows")
                result["table_markdown"] = ops.render(out, fmt="markdown")  # ready to show
            return result
        if action == "diff":
            old_meta, old = load("id")
            _, new = load("other_id")
            delta = ops.diff(old, new, key=list(args.get("key", [])))
            return {"ok": True, "counts": delta["counts"],
                    "changed": delta["changed"][:50], "added": delta["added"][:20],
                    "removed": delta["removed"][:20], "base": old_meta.wire()}
        if action == "patch":
            meta, table = load()
            patched, count = ops.patch(table, set_values=dict(args.get("set", {})),
                                       where=list(args.get("where", [])))
            result = saved(patched, "patch", meta, meta.title)
            result["rows_changed"] = count
            return result
        if action == "render":
            meta, table = load()
            text = ops.render(table, fmt=str(args.get("format", "markdown")),
                              max_rows=min(int(args.get("max_rows", 200)), ops.MAX_RENDER_ROWS))
            return {"ok": True, "artifact": meta.wire(), "rendered": text}
        if action == "save_note":
            if ctx.save_note is None:
                raise ArtifactError("notes aren't available here")
            meta, table = load()
            text = ops.render(table, fmt=str(args.get("format", "markdown")))
            title = str(args.get("title") or meta.title)[:120]
            note = ctx.save_note(title, text)
            return {"ok": bool(note.get("ok", True)), "note": note, "artifact": meta.wire()}
        if action in ("pipeline", "resume"):
            if ctx.run_plan is None:
                raise ArtifactError("plans aren't available here")
            plan = args.get("plan")
            if not isinstance(plan, Mapping):
                raise ArtifactError("plan is required")
            decisions = args.get("decisions") if action == "resume" else None
            return ctx.run_plan(plan, decisions, bool(args.get("independent", False)))
    except TableError as exc:
        return {"ok": False, "error": str(exc)}
    except ArtifactError as exc:
        return {"ok": False, "error": str(exc)}
    raise ArtifactError(f"unknown action {action!r}")
