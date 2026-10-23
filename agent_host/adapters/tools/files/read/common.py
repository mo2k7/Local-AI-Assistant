"""Shared output limits and pagination for document readers."""

from typing import Any

MAX_BYTES = 200 * 1024**2
MAX_MEMBER = 10 * 1024**2
MAX_EXPANDED = 50 * 1024**2


def unavailable(kind: str, message: str) -> dict[str, Any]:
    return {"kind": kind, "text": "", "truncated": False, "message": message}


def paginate(kind: str, text: str, arguments: dict[str, Any], *,
             tables: list[str] | None = None, pages: int | None = None,
             next_page: int | None = None) -> dict[str, Any]:
    maximum = int(arguments.get("max_chars", 40000))
    offset = int(arguments.get("offset", 0))
    remaining = text[offset:]
    more_text = len(remaining) > maximum
    result: dict[str, Any] = {
        "kind": kind, "text": remaining[:maximum],
        "truncated": more_text or next_page is not None,
    }
    if pages is not None:
        result["pages"] = pages
    if tables:
        budget = maximum
        kept = []
        for table in tables:
            if budget <= 0:
                break
            kept.append(table[:budget])
            budget -= len(kept[-1])
        result["tables"] = kept
    if more_text or next_page is not None:
        continuation = dict(arguments)
        if more_text:
            continuation["offset"] = offset + maximum
        else:
            continuation["page"] = next_page
            continuation.pop("offset", None)
        result["next"] = continuation
    return result


def markdown_table(rows: list[list[Any]]) -> str:
    if not rows:
        return ""
    # Output and per-cell limits also bound huge spreadsheet dimensions.
    escaped = [[str(cell if cell is not None else "").replace("|", "\\|")
                .replace("\n", " ")[:4000] for cell in row[:50]] for row in rows[:200]]
    header = escaped[0]
    lines = ["| " + " | ".join(header) + " |", "| " + " | ".join("---" for _ in header) + " |"]
    lines.extend("| " + " | ".join(row) + " |" for row in escaped[1:])
    return "\n".join(lines)
