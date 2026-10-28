"""Exact table operations for artifact dataflow (Session 7, spec §12, §13).

Deterministic, model-free: read ranges, exact filters, projection, joins, aggregation, sorting,
diffing, patching and rendering. Semantics the spec names are explicit:
- null: a comparison with null is never true (only ``is_null`` / ``not_null`` match it), an
  aggregate skips nulls and reports how many it skipped;
- numbers: values that look numeric are compared and summed as ``Decimal`` (no float drift);
- duplicates and multiplicity: joins keep every matching pair; nothing is deduplicated unless
  ``distinct`` is asked for;
- ordering: rows keep their input order unless ``sort`` is asked for (stable).
"""

from __future__ import annotations

import csv
import io
import json
import re
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from decimal import Decimal, InvalidOperation
from typing import Any, Final

Row = dict[str, Any]
MAX_ROWS: Final = 200_000
MAX_EXPONENT: Final = 100          # |adjusted exponent| above this is text, not a number
MAX_RENDER_ROWS: Final = 2_000
_OPS: Final = frozenset({"=", "!=", "<", "<=", ">", ">=", "contains", "in", "not_in",
                         "is_null", "not_null", "starts_with"})
_AGGS: Final = frozenset({"count", "count_rows", "sum", "min", "max", "avg", "count_distinct"})


class TableError(ValueError):
    """The operation can't be applied as asked (unknown column, bad operator, ...)."""


@dataclass(frozen=True)
class Table:
    columns: tuple[str, ...]
    rows: tuple[Row, ...]
    complete: bool = True            # False when the source itself was cut short
    notes: tuple[str, ...] = field(default=())

    def __post_init__(self) -> None:
        if len(self.rows) > MAX_ROWS:
            raise TableError(f"tables are limited to {MAX_ROWS} rows")

    @property
    def row_count(self) -> int:
        return len(self.rows)

    def require(self, *names: str) -> None:
        missing = [n for n in names if n not in self.columns]
        if missing:
            raise TableError(f"unknown column(s): {', '.join(missing)}; "
                             f"columns are: {', '.join(self.columns)}")


def is_null(value: Any) -> bool:
    return value is None or (isinstance(value, str) and value.strip() == "")


def as_number(value: Any) -> Decimal | None:
    number = _parse_number(value)
    if number is None or abs(number.adjusted()) > MAX_EXPONENT:
        return None                # a huge exponent would render as a huge string
    return number


def _parse_number(value: Any) -> Decimal | None:
    if isinstance(value, bool) or is_null(value):
        return None
    if isinstance(value, Decimal):
        return value if value.is_finite() else None
    if isinstance(value, int):
        return Decimal(value) if abs(value) < 10 ** (MAX_EXPONENT + 1) else None
    if isinstance(value, float):
        return Decimal(repr(value))
    if isinstance(value, str):
        text = value.strip().replace(",", "")
        for symbol in ("$", "€", "£", "¥"):
            text = text.replace(symbol, "")
        try:
            number = Decimal(text)
        except InvalidOperation:
            return None
        return number if number.is_finite() else None
    return None


def _compare_key(value: Any) -> tuple[int, Any]:
    """Ordering key: numbers by value, text case-insensitively (sorting and range filters)."""
    number = as_number(value)
    if number is not None:
        return (0, number)
    return (1, str(value).casefold())


def _eq_key(value: Any) -> tuple[int, Any]:
    """Equality key: numbers by value (``10.10`` = ``10.1``), text exactly (case kept)."""
    number = as_number(value)
    if number is not None:
        return (0, number)
    return (1, "" if value is None else str(value))


# -- construction ----------------------------------------------------------------------


def from_records(records: Iterable[Mapping[str, Any]], *, complete: bool = True) -> Table:
    rows: list[Row] = []
    columns: dict[str, None] = {}
    for record in records:
        if not isinstance(record, Mapping):
            raise TableError("every record must be an object")
        row = {str(k): v for k, v in record.items()}
        for key in row:
            columns.setdefault(key, None)
        rows.append(row)
        if len(rows) > MAX_ROWS:
            raise TableError(f"tables are limited to {MAX_ROWS} rows")
    names = tuple(columns)
    return Table(names, tuple({c: r.get(c) for c in names} for r in rows), complete)


def from_csv(text: str, *, complete: bool = True) -> Table:
    sample = text[:8192]
    try:
        dialect: Any = csv.Sniffer().sniff(sample, delimiters=",;\t|")
    except csv.Error:
        dialect = csv.excel
    reader = csv.reader(io.StringIO(text), dialect)
    try:
        header = next(reader)
    except StopIteration:
        return Table((), (), complete)
    names = _unique([h.strip() or f"column_{i + 1}" for i, h in enumerate(header)])
    rows = []
    ragged = 0
    for raw in reader:
        if not raw:
            continue
        if len(raw) != len(names):
            ragged += 1
        rows.append({name: (raw[i] if i < len(raw) else None) for i, name in enumerate(names)})
    notes = (f"{ragged} row(s) had a different number of fields than the header",) if ragged \
        else ()
    return Table(tuple(names), tuple(rows), complete, notes)


_MD_RULE = re.compile(r"^\|(?:\s*:?-{3,}:?\s*\|)+$")
_MD_SPLIT = re.compile(r"(?<!\\)\|")


def is_markdown_table(text: str) -> bool:
    """A pipe table as the files tool writes a sheet: ``| a | b |`` then ``| --- | --- |``."""
    lines = text.lstrip("\n").split("\n", 2)
    return (len(lines) >= 2 and _md_cells(lines[0]) is not None
            and bool(_MD_RULE.match(lines[1].strip())))


def _md_cells(line: str) -> list[str] | None:
    line = line.strip()
    if len(line) < 2 or not line.startswith("|") or not line.endswith("|"):
        return None
    return [cell.strip().replace("\\|", "|") for cell in _MD_SPLIT.split(line[1:-1])]


def from_markdown(text: str, *, complete: bool = True,
                  columns: Sequence[str] | None = None) -> Table:
    """One pipe table. With ``columns`` (a later page of the same sheet) its first line is a
    row, not a header. Only the rule right after the first line is skipped, as written."""
    raw_rows: list[list[str]] = []
    ragged = 0
    for index, line in enumerate(text.lstrip("\n").split("\n")):
        if not line.strip() or (index == 1 and _MD_RULE.match(line.strip())):
            continue
        cells = _md_cells(line)
        if cells is None:
            ragged += 1
            continue
        raw_rows.append(cells)
    if columns is None:
        if not raw_rows:
            return Table((), (), complete)
        header, raw_rows = raw_rows[0], raw_rows[1:]
        names = _unique([h or f"column_{i + 1}" for i, h in enumerate(header)])
    else:
        names = list(columns)
    if len(raw_rows) > MAX_ROWS:
        raise TableError(f"tables are limited to {MAX_ROWS} rows")
    rows = []
    for raw in raw_rows:
        if len(raw) != len(names):
            ragged += 1
        rows.append({name: (raw[i] if i < len(raw) else None) for i, name in enumerate(names)})
    notes = (f"{ragged} row(s) had a different number of fields than the header",) if ragged \
        else ()
    return Table(tuple(names), tuple(rows), complete, notes)


def from_text(text: str, *, complete: bool = True,
              columns: Sequence[str] | None = None) -> Table:
    """CSV/TSV text or a pipe table (a sheet as the files tool reads it)."""
    if columns is not None or is_markdown_table(text):
        return from_markdown(text, complete=complete, columns=columns)
    return from_csv(text, complete=complete)


def _unique(names: Sequence[str]) -> list[str]:
    seen: dict[str, int] = {}
    out = []
    for name in names:
        count = seen.get(name, 0)
        seen[name] = count + 1
        out.append(name if count == 0 else f"{name}_{count + 1}")
    return out


# -- operations -------------------------------------------------------------------------


def read_range(table: Table, *, start: int = 0, count: int = 50,
               columns: Sequence[str] = ()) -> Table:
    if start < 0 or count < 0:
        raise TableError("start and count must be >= 0")
    picked = project(table, columns) if columns else table
    return Table(picked.columns, picked.rows[start:start + count], table.complete, table.notes)


def _matches(value: Any, op: str, operand: Any) -> bool:
    if op == "is_null":
        return is_null(value)
    if op == "not_null":
        return not is_null(value)
    if is_null(value):
        return False                       # null never satisfies a comparison
    if op in ("in", "not_in"):
        if not isinstance(operand, list):
            raise TableError(f"'{op}' needs a list")
        found = any(_eq_key(value) == _eq_key(item) for item in operand)
        return found if op == "in" else not found
    if op == "contains":
        return str(operand).casefold() in str(value).casefold()
    if op == "starts_with":
        return str(value).casefold().startswith(str(operand).casefold())
    if op == "=":
        return _eq_key(value) == _eq_key(operand)
    if op == "!=":
        return _eq_key(value) != _eq_key(operand)
    left, right = _compare_key(value), _compare_key(operand)
    if left[0] != right[0]:
        return False                       # number vs text: no ordering is invented
    return {"<": left < right, "<=": left <= right, ">": left > right,
            ">=": left >= right}[op]


def exact_filter(table: Table, where: Sequence[Mapping[str, Any]], *,
                 mode: str = "all") -> Table:
    if mode not in ("all", "any"):
        raise TableError("mode must be all or any")
    conditions = []
    for cond in where:
        column, op = str(cond.get("column", "")), str(cond.get("op", "="))
        if op not in _OPS:
            raise TableError(f"unknown operator {op!r}")
        table.require(column)
        conditions.append((column, op, cond.get("value")))
    check = all if mode == "all" else any
    rows = tuple(r for r in table.rows if check(_matches(r.get(c), o, v)
                                                for c, o, v in conditions))
    return Table(table.columns, rows, table.complete, table.notes)


def project(table: Table, columns: Sequence[str]) -> Table:
    table.require(*columns)
    return Table(tuple(columns), tuple({c: r.get(c) for c in columns} for r in table.rows),
                 table.complete, table.notes)


def join(left: Table, right: Table, *, on: Sequence[str], how: str = "inner",
         right_prefix: str = "right_") -> Table:
    if how not in ("inner", "left"):
        raise TableError("how must be inner or left")
    left.require(*on)
    right.require(*on)
    index: dict[tuple[Any, ...], list[Row]] = {}
    for row in right.rows:
        if any(is_null(row.get(c)) for c in on):
            continue                       # null keys never join
        index.setdefault(tuple(_eq_key(row.get(c)) for c in on), []).append(row)
    extra = [c for c in right.columns if c not in on]
    renamed = {c: (f"{right_prefix}{c}" if c in left.columns else c) for c in extra}
    columns = (*left.columns, *(renamed[c] for c in extra))
    rows: list[Row] = []
    for row in left.rows:
        key = None if any(is_null(row.get(c)) for c in on) else \
            tuple(_eq_key(row.get(c)) for c in on)
        matches = index.get(key, []) if key is not None else []
        if len(rows) + max(1, len(matches)) > MAX_ROWS:   # refuse before building the rows
            raise TableError(f"the join would make more than {MAX_ROWS} rows; filter one "
                             "side first")
        for match in matches:              # every pair: multiplicity is preserved
            rows.append({**row, **{renamed[c]: match.get(c) for c in extra}})
        if not matches and how == "left":
            rows.append({**row, **{renamed[c]: None for c in extra}})
    return Table(tuple(columns), tuple(rows), left.complete and right.complete,
                 left.notes + right.notes)


def aggregate(table: Table, *, metrics: Sequence[Mapping[str, Any]],
              group_by: Sequence[str] = ()) -> Table:
    table.require(*group_by)
    specs = []
    for metric in metrics:
        fn, column = str(metric.get("fn", "")), str(metric.get("column", ""))
        if fn not in _AGGS:
            raise TableError(f"unknown aggregate {fn!r}")
        if fn != "count_rows":
            table.require(column)
        specs.append((fn, column, str(metric.get("as") or (f"{fn}_{column}" if column
                                                            else fn))))
    groups: dict[tuple[Any, ...], list[Row]] = {}
    order: list[tuple[Any, ...]] = []
    for row in table.rows:
        key = tuple(row.get(c) for c in group_by)
        if key not in groups:
            groups[key] = []
            order.append(key)
        groups[key].append(row)
    if not group_by and not groups:
        groups[()] = []
        order.append(())
    out_rows = []
    nulls_skipped = 0
    for key in order:
        rows = groups[key]
        result: Row = dict(zip(group_by, key))
        for fn, column, name in specs:
            if fn == "count_rows":
                result[name] = len(rows)
                continue
            values = [r.get(column) for r in rows]
            present = [v for v in values if not is_null(v)]
            nulls_skipped += len(values) - len(present)
            if fn == "count":
                result[name] = len(present)
            elif fn == "count_distinct":
                result[name] = len({_eq_key(v) for v in present})
            else:
                numbers = [as_number(v) for v in present]
                if fn in ("sum", "avg") and any(n is None for n in numbers):
                    raise TableError(f"column {column!r} has non-numeric values; "
                                     "filter them out first")
                nums = [n for n in numbers if n is not None]
                if fn == "sum":
                    result[name] = sum(nums, Decimal(0))
                elif fn == "avg":
                    result[name] = (sum(nums, Decimal(0)) / len(nums)) if nums else None
                elif fn in ("min", "max"):
                    if not present:
                        result[name] = None
                    else:
                        pick = min if fn == "min" else max
                        result[name] = pick(present, key=_compare_key)
        out_rows.append(result)
    notes = table.notes + ((f"{nulls_skipped} empty value(s) were skipped",)
                           if nulls_skipped else ())
    columns = (*group_by, *(name for _, _, name in specs))
    return Table(tuple(columns), tuple(out_rows), table.complete, notes)


def sort(table: Table, *, by: Sequence[Mapping[str, Any]]) -> Table:
    rows = list(table.rows)
    for spec in reversed(list(by)):        # stable multi-key sort
        column = str(spec.get("column", ""))
        table.require(column)
        descending = bool(spec.get("descending", False))
        present = [r for r in rows if not is_null(r.get(column))]
        empty = [r for r in rows if is_null(r.get(column))]
        present.sort(key=lambda r: _compare_key(r.get(column)), reverse=descending)
        rows = present + empty             # nulls last either way
    return Table(table.columns, tuple(rows), table.complete, table.notes)


def distinct(table: Table, *, columns: Sequence[str] = ()) -> Table:
    keys = tuple(columns) or table.columns
    table.require(*keys)
    seen: set[tuple[Any, ...]] = set()
    rows = []
    for row in table.rows:
        key = tuple(_eq_key(row.get(c)) for c in keys)
        if key not in seen:
            seen.add(key)
            rows.append(row)
    return Table(table.columns, tuple(rows), table.complete, table.notes)


def diff(old: Table, new: Table, *, key: Sequence[str]) -> dict[str, Any]:
    old.require(*key)
    new.require(*key)

    def index(table: Table) -> dict[tuple[Any, ...], Row]:
        out: dict[tuple[Any, ...], Row] = {}
        for row in table.rows:
            out.setdefault(tuple(_eq_key(row.get(c)) for c in key), row)
        return out

    before, after = index(old), index(new)
    added = [after[k] for k in after if k not in before]
    removed = [before[k] for k in before if k not in after]
    changed = []
    for k in after:
        if k in before:
            fields = sorted(c for c in set(old.columns) | set(new.columns)
                            if _eq_key(before[k].get(c)) != _eq_key(after[k].get(c)))
            if fields:
                changed.append({"key": {c: after[k].get(c) for c in key}, "fields": fields,
                                "before": {c: before[k].get(c) for c in fields},
                                "after": {c: after[k].get(c) for c in fields}})
    return {"added": added, "removed": removed, "changed": changed,
            "counts": {"added": len(added), "removed": len(removed), "changed": len(changed),
                       "unchanged": len(after) - len(added) - len(changed)}}


def patch(table: Table, *, set_values: Mapping[str, Any],
          where: Sequence[Mapping[str, Any]] = ()) -> tuple[Table, int]:
    table.require(*set_values)
    matched = {id(r) for r in exact_filter(table, where).rows} if where else \
        {id(r) for r in table.rows}
    rows = tuple({**r, **set_values} if id(r) in matched else r for r in table.rows)
    return Table(table.columns, rows, table.complete, table.notes), len(matched)


# -- rendering -------------------------------------------------------------------------


def cell(value: Any) -> str:
    if value is None:
        return ""
    if isinstance(value, Decimal):
        text = format(value, "f")          # the exact scale is kept: 3.50 stays 3.50 (units)
        return "0" if text.lstrip("-").strip("0.") == "" and text.startswith("-") else text
    if isinstance(value, (dict, list)):
        return json.dumps(value, ensure_ascii=False, default=str)
    return str(value)


def render(table: Table, *, fmt: str = "markdown", max_rows: int = MAX_RENDER_ROWS) -> str:
    rows = table.rows[:max_rows]
    cut = table.row_count - len(rows)
    if fmt == "csv":
        buffer = io.StringIO()
        writer = csv.writer(buffer)
        writer.writerow(table.columns)
        for row in rows:
            writer.writerow([cell(row.get(c)) for c in table.columns])
        text = buffer.getvalue()
    elif fmt == "json":
        text = json.dumps([{c: cell(r.get(c)) if isinstance(r.get(c), Decimal) else r.get(c)
                            for c in table.columns} for r in rows], ensure_ascii=False,
                          default=str, indent=1)
    elif fmt == "markdown":
        def esc(text: str) -> str:
            return text.replace("|", "\\|").replace("\n", " ")
        lines = ["| " + " | ".join(esc(c) for c in table.columns) + " |",
                 "|" + "|".join(" --- " for _ in table.columns) + "|"]
        lines += ["| " + " | ".join(esc(cell(r.get(c))) for c in table.columns) + " |"
                  for r in rows]
        text = "\n".join(lines)
    elif fmt == "bar_chart":
        if len(table.columns) < 2:
            raise TableError("a bar chart needs a label column and a value column")
        label, value = table.columns[0], table.columns[1]
        numbers = [as_number(r.get(value)) for r in rows]
        top = max((n for n in numbers if n is not None), default=Decimal(0))
        width = 30
        lines = []
        for row, number in zip(rows, numbers):
            bar = "█" * (int(number / top * width) if number and top > 0 else 0)
            lines.append(f"{cell(row.get(label))[:24]:<24} {bar} {cell(number)}")
        text = "\n".join(lines)
    else:
        raise TableError("format must be markdown, csv, json or bar_chart")
    if cut > 0:
        text += f"\n… {cut} more row(s) not shown"
    return text
