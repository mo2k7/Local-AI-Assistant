"""Shared output limits and pagination for document readers."""

from typing import Any

IMAGE_TYPES = frozenset({
    "png", "jpg", "jpeg", "heic", "tiff", "tif", "bmp", "webp", "gif",
})

MAX_BYTES = 200 * 1024**2
MAX_MEMBER = 10 * 1024**2
MAX_EXPANDED = 50 * 1024**2


def unavailable(kind: str, message: str) -> dict[str, Any]:
    return {"kind": kind, "text": "", "truncated": False, "message": message}


def paginate(kind: str, text: str, arguments: dict[str, Any], *,
             pages: int | None = None,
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


def paginate_blocks(kind: str, blocks: list[str | list[str]], arguments: dict[str, Any], *,
                    pages: int | None = None, next_page: int | None = None,
                    omissions: list[str] | None = None) -> dict[str, Any]:
    """Paginate prose and tables together, in document order.

    `blocks` holds prose strings and tables (lists of Markdown lines). Each table is
    returned once in `tables`, marked in `text` as [Table N] (or "[Table N,
    continued]" with its header repeated). Text and tables together never exceed
    max_chars; `offset` counts characters of prose and table lines, and a
    continuation resumes at the next unread row, so following `next` reaches every
    row exactly once.
    """
    maximum = int(arguments.get("max_chars", 40000))
    cursor = int(arguments.get("offset", 0))
    units: list[tuple[int | None, str, int]] = []
    tables: list[list[str]] = []
    for block in blocks:
        if isinstance(block, str):
            units.append((None, block + "\n\n", 0))
        elif block:
            tables.append(block)
            units.extend((len(tables) - 1, line + "\n", row) for row, line in enumerate(block))
    total = sum(len(unit) for _table, unit, _row in units)
    text_parts: list[str] = []
    fragments: dict[int, list[str]] = {}
    used = 0
    position = 0
    for table, unit, row in units:
        start = position
        position += len(unit)
        if position <= cursor:
            continue
        piece = unit[cursor - start:] if cursor > start else unit
        extra_text = extra_table = ""
        if table is not None and table not in fragments:
            continued = row > 0 or cursor > start
            extra_text = f"[Table {table + 1}{', continued' if continued else ''}]\n\n"
            if continued and row >= 2:
                extra_table = "".join(line + "\n" for line in tables[table][:2])
        room = maximum - used - len(extra_text) - len(extra_table)
        if room < len(piece) and extra_table and used == 0:
            extra_table = ""  # Small page: a whole row beats repeating the header.
            room = maximum - len(extra_text)
        if room < len(piece) and (table is not None and used > 0 and cursor == start):
            break  # Keep rows whole; the next page starts at this row.
        if room < 1:
            if used > 0:
                break
            extra_text = extra_text if len(extra_text) < maximum else ""
            extra_table = ""
            room = max(1, maximum - len(extra_text))
        take = piece[:room]
        if table is None:
            text_parts.append(take)
        else:
            if table not in fragments:
                fragments[table] = [extra_table] if extra_table else []
                text_parts.append(extra_text)
            fragments[table].append(take)
        used += len(take) + len(extra_text) + len(extra_table)
        cursor = start + (len(unit) - len(piece)) + len(take)
        if len(take) < len(piece):
            break
    more = cursor < total
    result: dict[str, Any] = {
        "kind": kind,
        "text": "".join(text_parts).rstrip("\n"),
        "truncated": more or next_page is not None or bool(omissions),
    }
    if pages is not None:
        result["pages"] = pages
    if fragments:
        result["tables"] = ["".join(lines).rstrip("\n") for _index, lines in
                            sorted(fragments.items())]
    if omissions:
        result["omissions"] = list(dict.fromkeys(omissions))
        result["message"] = (
            "Can't read this document completely within the table limits. "
            "Some table content is omitted; export a smaller table or plain text."
        )
    if more or next_page is not None:
        continuation = dict(arguments)
        if more:
            continuation["offset"] = cursor
        else:
            continuation["page"] = next_page
            continuation.pop("offset", None)
        result["next"] = continuation
    return result
