# ADR-0008: Artifacts move by reference through one `artifact` tool

Status: accepted (2026-10-27)

- Artifacts live in L4 with a contract (id, version, hash, schema, sources, completeness, counts,
  locations, scope, error). The `artifact` tool (schema `schemas/artifact.json`, T0 except `export`)
  runs exact operations in code: describe, read ranges, filter, project, join, aggregate, diff, patch
  (a new version), render (Markdown/CSV tables, chart specs), pipeline (a typed plan, ADR-0009).
- Disk writes never happen inside `artifact`: `export` returns content for the `files` tool's normal
  propose → card → apply path, so approvals, Trash and undo are unchanged.
- Tool results above a size threshold become artifacts automatically; the model sees a description
  and the first rows, and can ask for exact ranges.
