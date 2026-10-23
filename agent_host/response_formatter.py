"""Markdown formatters for tool execution output.

Each tool type has a dedicated formatter that converts raw execution
dictionaries into clean, human-readable markdown.  The primary entry
point is ``format_tool_execution_output`` which dispatches to the
correct per-tool formatter.

The Python backend is the **primary** formatter.  The Swift
``ToolResultFormatter`` acts as a defensive fallback only.
"""

from __future__ import annotations

import json
import re
import time
from pathlib import Path
from typing import Any


def format_tool_execution_output(
    tool_name: str,
    execution: dict[str, object],
) -> tuple[str, str]:
    """Build user-facing content + concise summary for executed tools.

    Args:
        tool_name: The canonical tool name (e.g. ``files``).
        execution: The full execution dict returned by ``ToolExecutor.execute``.

    Returns:
        A ``(content, summary)`` tuple where *content* is the full markdown
        and *summary* is a truncated version suitable for status notifications.
    """
    normalized = str(tool_name).strip().lower()
    execution_tool = str(execution.get("tool", "")).strip().lower()
    if normalized != execution_tool and execution_tool:
        normalized = execution_tool

    output = _extract_output_dict(execution)

    formatter = _FORMATTERS.get(normalized)
    if formatter is not None:
        return formatter(output, execution)

    # Fallback: provide readable markdown instead of raw JSON.
    return _format_unknown_tool(normalized or "unknown_tool", execution)


# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

def _extract_output_dict(execution: dict[str, object]) -> dict[str, object]:
    """Normalise the ``output`` field to a dict."""
    output = execution.get("output")
    if isinstance(output, dict):
        return output
    if isinstance(output, str):
        try:
            parsed = json.loads(output)
        except json.JSONDecodeError:
            parsed = None
        return parsed if isinstance(parsed, dict) else {}
    return {}


def _format_unknown_tool(
    tool_name: str,
    execution: dict[str, object],
) -> tuple[str, str]:
    ok_value = execution.get("ok")
    status = "succeeded" if ok_value is True else "did not complete successfully"
    error_text = str(execution.get("error", "")).strip()
    output = _extract_output_dict(execution)

    lines = [
        f"**Tool Execution Result**: `{tool_name}`",
        "",
        f"- Status: {status}",
    ]

    if error_text:
        lines.append(f"- Error: {error_text}")

    if output:
        lines.append("- Output highlights:")
        for key, value in list(output.items())[:8]:
            rendered_value = _render_fallback_value(value)
            lines.append(f"  - **{key}**: {rendered_value}")
        if len(output) > 8:
            lines.append(f"  - ... {len(output) - 8} more field(s) omitted")
    else:
        lines.append("- Output: no structured fields were returned.")

    content = "\n".join(lines)
    return content, content[:1200]


def _render_fallback_value(value: object) -> str:
    if value is None:
        return "none"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, str):
        text = value.strip()
        if not text:
            return "(empty)"
        return text if len(text) <= 200 else f"{text[:200]}…"
    if isinstance(value, list):
        if not value:
            return "[]"
        preview = ", ".join(_render_fallback_value(item) for item in value[:5])
        if len(value) > 5:
            return f"[{preview}, …] ({len(value)} items)"
        return f"[{preview}]"
    if isinstance(value, dict):
        keys = list(value.keys())
        preview = ", ".join(str(key) for key in keys[:5])
        if len(keys) > 5:
            preview += ", …"
        return f"{{{preview}}}"
    try:
        serialized = json.dumps(value, ensure_ascii=False)
    except Exception:
        serialized = str(value)
    serialized = serialized.strip()
    return serialized if len(serialized) <= 200 else f"{serialized[:200]}…"


def _human_size(size_bytes: object) -> str:
    """Convert bytes to a human-readable string."""
    if isinstance(size_bytes, bool):
        return "—"
    if not isinstance(size_bytes, (int, float, str, bytes, bytearray)):
        return "—"
    try:
        raw = int(size_bytes)
    except (TypeError, ValueError):
        return "—"
    if raw < 0:
        return "—"
    n = float(raw)
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if abs(n) < 1024.0:
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024.0
    return f"{n:.1f} PB"


def _ts_to_str(ts: object) -> str:
    """Convert a Unix timestamp to a human-readable date string."""
    try:
        value = float(ts)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return "—"
    try:
        return time.strftime("%Y-%m-%d %H:%M", time.localtime(value))
    except (OSError, OverflowError, ValueError):
        return "—"


def _compact_warning_line(warnings: object, *, limit: int = 1) -> str:
    if not isinstance(warnings, list):
        return ""
    normalized = [
        str(item).strip()
        for item in warnings
        if str(item).strip()
    ]
    if not normalized:
        return ""
    visible = normalized[:max(1, limit)]
    summary = " | ".join(visible)
    if len(summary) > 180:
        summary = summary[:177].rstrip() + "..."
    remaining = len(normalized) - len(visible)
    if remaining > 0:
        summary += f" (+{remaining} more)"
    return summary


# ---------------------------------------------------------------------------
# Per-tool formatters
# ---------------------------------------------------------------------------

def _format_file_matches(
    output: dict[str, object],
    execution: dict[str, object],
) -> tuple[str, str]:
    query = str(output.get("query", "")).strip()
    matches = output.get("matches")
    match_rows = matches if isinstance(matches, list) else []

    if not match_rows:
        message = (
            "No files found."
            + (f" Query: {query}." if query else "")
            + " Try a more specific filename, extension, or folder keyword."
        )
        return message, message

    lines = [f"Found {len(match_rows)} matching file(s). Click any link to open it:"]
    rendered = 0
    for item in match_rows[:20]:
        if not isinstance(item, dict):
            continue
        path_raw = str(item.get("path", "")).strip()
        if not path_raw:
            continue

        path_obj = Path(path_raw).expanduser()
        if not path_obj.is_absolute():
            path_obj = (Path.cwd() / path_obj).resolve(strict=False)
        else:
            path_obj = path_obj.resolve(strict=False)

        label_raw = str(item.get("name", "")).strip() or path_obj.name or str(path_obj)
        label = label_raw.replace("[", r"\[").replace("]", r"\]")
        path_display = str(item.get("display_path", "")).strip() or str(path_obj)
        path_literal = path_display.replace("`", r"\`")

        file_uri_raw = item.get("uri")
        file_uri = str(file_uri_raw).strip() if isinstance(file_uri_raw, str) else ""
        if not file_uri:
            try:
                file_uri = path_obj.as_uri()
            except ValueError:
                file_uri = ""

        if file_uri:
            lines.append(f"- [{label}]({file_uri}) (`{path_literal}`)")
        else:
            lines.append(f"- `{path_literal}`")
        rendered += 1

    if rendered == 0:
        message = (
            "No files found."
            + (f" Query: {query}." if query else "")
            + " Try a more specific filename, extension, or folder keyword."
        )
        return message, message

    if bool(output.get("truncated")):
        reason = str(output.get("truncated_reason", "")).strip()
        if reason:
            lines.append(f"Search scan truncated: {reason}. Refine query for deeper results.")
        else:
            lines.append("Search scan reached the limit; refine query for deeper results.")
    scanned_entries = output.get("scanned_entries")
    if isinstance(scanned_entries, int):
        lines.append(f"Scanned entries: {scanned_entries}.")
    next_token = output.get("next_token")
    if isinstance(next_token, str) and next_token.strip():
        lines.append("More results are available. Ask for the next page to continue the search.")

    content = "\n".join(lines)
    summary = "\n".join(lines[:8])
    return content, summary


def _format_file_apply(
    output: dict[str, object],
    execution: dict[str, object],
) -> tuple[str, str]:
    plan_id = str(execution.get("plan_id", output.get("plan_id", ""))).strip()
    applied = execution.get("applied", output.get("applied", 0))
    failed = execution.get("failed", output.get("failed", 0))
    skipped = execution.get("skipped", output.get("skipped", 0))
    replay = bool(execution.get("idempotent_replay", output.get("idempotent_replay", False)))
    results = execution.get("results", output.get("results"))
    if not isinstance(results, list):
        results = []

    lines = [
        f"**Operations Applied** — plan `{plan_id}`",
        f"Applied: {applied} | Failed: {failed} | Skipped: {skipped}",
        "",
    ]
    if replay:
        lines.append("Idempotency replay: returned cached result for this idempotency key.")
        lines.append("")
    for result in results:
        if not isinstance(result, dict):
            continue
        idx = result.get("index")
        if isinstance(idx, int) and idx >= 0:
            index_label = str(idx + 1)
        elif idx is None or str(idx).strip() == "":
            index_label = "?"
        else:
            index_label = str(idx)
        op_kind = str(result.get("op", "—"))
        ok = result.get("ok", False)
        skipped_entry = bool(result.get("skipped", False))
        src = str(result.get("src", "—"))
        dest = result.get("dest")
        error = str(result.get("error", "")).strip()
        delete_mode = str(result.get("delete_mode", "")).strip()
        overwrite_policy = str(result.get("overwrite_policy", "")).strip()
        overwrite_suffix = f" [policy: {overwrite_policy}]" if overwrite_policy else ""

        icon = "⏭️" if skipped_entry else ("✅" if ok else "❌")
        if skipped_entry:
            lines.append(f"{index_label}. {icon} **skipped** — {error}")
            continue
        if ok and dest:
            lines.append(
                f"{index_label}. {icon} **{op_kind}** `{src}` → `{dest}`{overwrite_suffix}"
            )
        elif ok and op_kind == "delete":
            suffix = " (moved to Trash)" if "trash" in delete_mode else ""
            lines.append(f"{index_label}. {icon} **{op_kind}** `{src}`{suffix}{overwrite_suffix}")
        elif ok:
            lines.append(f"{index_label}. {icon} **{op_kind}** `{src}`{overwrite_suffix}")
        else:
            lines.append(f"{index_label}. {icon} **{op_kind}** `{src}` — {error}")

    content = "\n".join(lines)
    return content, content[:1200]


def _format_browse_web(
    output: dict[str, object],
    execution: dict[str, object],
) -> tuple[str, str]:
    final_url = str(output.get("final_url", output.get("url", ""))).strip()
    title = str(output.get("title", "")).strip()
    profile = str(output.get("effective_browse_profile", "")).strip().lower()
    content = str(output.get("text", output.get("content", ""))).strip()
    content_type = str(output.get("content_type", "")).strip() or "unknown"
    warning_line = _compact_warning_line(output.get("policy_warnings"), limit=1)

    if final_url:
        label = title or final_url
        source_line = f"Source: [{label}]({final_url})"
    else:
        source_line = f"Source: {title or 'unknown'}"

    lines = ["**Web Browse**"]
    lines.append(source_line)

    if profile and profile != "strict":
        lines.append(f"Browse profile: `{profile}`")
        if warning_line:
            lines.append(
                f"Policy notice: `{profile}` browsing allowed this result with policy warnings."
            )
        else:
            lines.append(
                f"Policy notice: relaxed `{profile}` browsing rules were active for this fetch."
            )

    if warning_line:
        lines.append("")
        lines.append(f"Caution: {warning_line}")

    if content:
        lines.extend(["", content])
    else:
        lines.append("")
        lines.append(f"No extractable text was returned (`{content_type}`).")

    rendered = "\n".join(lines)
    summary_lines = [line for line in lines if line]
    summary = "\n".join(summary_lines[:5])
    return rendered, summary[:1200]


# ---------------------------------------------------------------------------
# Dispatcher table
# ---------------------------------------------------------------------------

def _format_files(output: dict[str, Any], execution: dict[str, object]) -> tuple[str, str]:
    if "diff_lines" in output:
        lines = [str(output.get("summary", "File changes")), ""]
        lines.extend(f"- {line}" for line in output.get("diff_lines", []))
        lines.append(f"\nPlan: `{output.get('plan_id', '')}`. Approval is required before applying.")
        content = "\n".join(lines)
    elif "text" in output:
        content = str(output.get("text") or output.get("message") or "No readable text found.")
        tables = output.get("tables")
        if isinstance(tables, list):
            markers = re.findall(r"\[Table \d+(?:, continued)?\]", content)
            for index, table in enumerate(tables):
                marker = markers[index] if index < len(markers) else None
                content = (content.replace(marker, str(table), 1) if marker
                           else f"{content}\n\n{table}")
        if output.get("truncated"):
            content += "\n\nMore content is available on the next page."
    elif "results" in output and "applied" not in output:
        content, _ = _format_file_matches({"matches": output["results"]}, execution)
        notes = output.get("notes", [])
        if isinstance(notes, list) and notes:
            content += "\n\n" + "\n".join(str(note) for note in notes)
    elif "applied" in output:
        return _format_file_apply(output, execution)
    elif "undo_token" in output:
        content = f"Done: `{output.get('path', '')}`\n\nUndo token: `{output['undo_token']}` (1 hour)."
    elif "undone" in output:
        content = f"Undid the {output['undone']} change."
    elif "size" in output:
        content = (
            f"{output.get('kind', 'File')} · {_human_size(output['size'])}"
            f" · modified {_ts_to_str(output.get('modified'))}"
        )
    else:
        return _format_unknown_tool("files", execution)
    return content, content[:1200]


_FORMATTERS: dict[
    str,
    Any,
] = {
    "files": _format_files,
    "browse_web": _format_browse_web,
}
