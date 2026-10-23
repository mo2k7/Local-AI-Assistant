"""Shared output limits and pagination for document readers."""

from typing import Any

MAX_BYTES = 200 * 1024**2
MAX_MEMBER = 10 * 1024**2
MAX_EXPANDED = 50 * 1024**2


def unavailable(kind: str, message: str) -> dict[str, Any]:
    return {"kind": kind, "text": "", "truncated": False, "message": message}


def paginate(kind: str, text: str, arguments: dict[str, Any], *,
             tables: list[str] | None = None, pages: int | None = None,
             next_page: int | None = None,
             omissions: list[str] | None = None) -> dict[str, Any]:
    maximum = int(arguments.get("max_chars", 40000))
    offset = int(arguments.get("offset", 0))
    remaining = text[offset:]
    more_text = len(remaining) > maximum
    result: dict[str, Any] = {
        "kind": kind, "text": remaining[:maximum],
        "truncated": more_text or next_page is not None or bool(omissions),
    }
    if pages is not None:
        result["pages"] = pages
    if omissions:
        result["omissions"] = list(dict.fromkeys(omissions))
        result["message"] = (
            "Can't read this document completely within the table limits. "
            "Some table content is omitted; export a smaller table or plain text."
        )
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


def markdown_table(rows: list[list[Any]], *, omissions: list[str] | None = None) -> str:
    if not rows:
        return ""
    def escape(cell: Any) -> str:
        return str(cell if cell is not None else "").replace("|", "\\|").replace("\n", " ")

    escaped = [[escape(cell) for cell in row[:50]] for row in rows[:200]]
    # Probe one beyond each dimension in callers; disclose loss independently of
    # character pagination so a small but wide table never claims completeness.
    if omissions is not None:
        if len(rows) > 200:
            omissions.append("Table rows beyond 200 omitted")
        if any(len(row) > 50 for row in rows):
            omissions.append("Table columns beyond 50 omitted")
        if any(len(cell) > 4000 for row in escaped for cell in row):
            omissions.append("Table cell text beyond 4000 characters omitted")
    escaped = [[cell[:4000] for cell in row] for row in escaped]
    header = escaped[0]
    lines = ["| " + " | ".join(header) + " |", "| " + " | ".join("---" for _ in header) + " |"]
    lines.extend("| " + " | ".join(row) + " |" for row in escaped[1:])
    return "\n".join(lines)
