"""Exact table operations (spec §12, §13: nulls, units, ordering, duplicates, groups)."""

from __future__ import annotations

from decimal import Decimal

import pytest

from agent_host.core.execution import table_ops as ops
from agent_host.core.execution.table_ops import TableError

CSV = ("vendor,amount,month\nAcme,10.10,Jan\nBolt,0.20,Jan\nAcme,,Feb\n"
       "Cora,\"1,000.05\",Feb\nBolt,0.10,Feb\n")


@pytest.fixture
def t() -> ops.Table:
    return ops.from_csv(CSV)


def test_csv_parses_with_header_and_keeps_order(t):
    assert t.columns == ("vendor", "amount", "month") and t.row_count == 5
    assert [r["vendor"] for r in t.rows] == ["Acme", "Bolt", "Acme", "Cora", "Bolt"]


def test_sum_is_exact_decimal_and_reports_skipped_nulls(t):
    out = ops.aggregate(t, metrics=[{"fn": "sum", "column": "amount", "as": "total"}])
    assert out.rows[0]["total"] == Decimal("1010.45")       # 10.10 + 0.20 + 1000.05 + 0.10
    assert out.notes == ("1 empty value(s) were skipped",)


def test_group_by_keeps_first_seen_group_order(t):
    out = ops.aggregate(t, group_by=["vendor"], metrics=[
        {"fn": "sum", "column": "amount", "as": "total"}, {"fn": "count_rows", "as": "rows"},
        {"fn": "count", "column": "amount", "as": "with_amount"}])
    assert [(r["vendor"], r["total"], r["rows"], r["with_amount"]) for r in out.rows] == [
        ("Acme", Decimal("10.10"), 2, 1), ("Bolt", Decimal("0.30"), 2, 2),
        ("Cora", Decimal("1000.05"), 1, 1)]


def test_null_never_satisfies_a_comparison_only_is_null_matches_it(t):
    assert ops.exact_filter(t, [{"column": "amount", "op": "<", "value": 5}]).row_count == 2
    assert ops.exact_filter(t, [{"column": "amount", "op": "!=", "value": 5}]).row_count == 4
    assert [r["month"] for r in ops.exact_filter(
        t, [{"column": "amount", "op": "is_null"}]).rows] == ["Feb"]


def test_number_and_text_never_get_an_invented_order(t):
    assert ops.exact_filter(t, [{"column": "vendor", "op": ">", "value": 3}]).row_count == 0


def test_join_keeps_every_pair_and_null_keys_never_join():
    left = ops.from_records([{"id": 1, "x": "a"}, {"id": 1, "x": "b"}, {"id": None, "x": "c"}])
    right = ops.from_records([{"id": 1, "y": "p"}, {"id": 1, "y": "q"}, {"id": None, "y": "r"}])
    inner = ops.join(left, right, on=["id"])
    assert sorted((r["x"], r["y"]) for r in inner.rows) == [("a", "p"), ("a", "q"),
                                                            ("b", "p"), ("b", "q")]
    outer = ops.join(left, right, on=["id"], how="left")
    assert outer.row_count == 5 and {"x": "c", "id": None, "y": None} in list(outer.rows)


def test_join_renames_clashing_columns():
    a = ops.from_records([{"k": 1, "name": "left"}])
    b = ops.from_records([{"k": 1, "name": "right"}])
    assert ops.join(a, b, on=["k"]).rows[0] == {"k": 1, "name": "left", "right_name": "right"}


def test_sort_is_stable_and_puts_nulls_last(t):
    out = ops.sort(t, by=[{"column": "amount", "descending": True}])
    assert [r["amount"] for r in out.rows] == ["1,000.05", "10.10", "0.20", "0.10", ""]


def test_distinct_only_when_asked(t):
    assert ops.distinct(t, columns=["vendor"]).row_count == 3
    assert ops.project(t, ["vendor"]).row_count == 5        # duplicates are kept by default


def test_diff_by_key():
    old = ops.from_records([{"id": 1, "v": "a"}, {"id": 2, "v": "b"}])
    new = ops.from_records([{"id": 2, "v": "B"}, {"id": 3, "v": "c"}])
    result = ops.diff(old, new, key=["id"])
    assert result["counts"] == {"added": 1, "removed": 1, "changed": 1, "unchanged": 0}
    assert result["changed"][0] == {"key": {"id": 2}, "fields": ["v"], "before": {"v": "b"},
                                    "after": {"v": "B"}}


def test_patch_sets_values_only_where_matched(t):
    patched, count = ops.patch(t, set_values={"month": "Mar"},
                               where=[{"column": "vendor", "op": "=", "value": "Bolt"}])
    assert count == 2 and [r["month"] for r in patched.rows] == ["Jan", "Mar", "Feb", "Feb", "Mar"]
    assert [r["month"] for r in t.rows] == ["Jan", "Jan", "Feb", "Feb", "Feb"]  # immutable


def test_render_markdown_csv_and_chart_exactly():
    table = ops.from_records([{"vendor": "A|x", "total": Decimal("10.50")},
                              {"vendor": "B", "total": Decimal("5.00")}])
    # Decimals keep their exact scale (units): 10.50 is not rewritten as 10.5.
    assert ops.render(table) == ("| vendor | total |\n| --- | --- |\n| A\\|x | 10.50 |\n"
                                 "| B | 5.00 |")
    assert ops.render(table, fmt="csv") == "vendor,total\r\nA|x,10.50\r\nB,5.00\r\n"
    chart = ops.render(table, fmt="bar_chart").splitlines()
    assert chart[0].endswith("█" * 30 + " 10.50") and chart[1].endswith("█" * 14 + " 5.00")  # int(5 / 10.5 × 30)


def test_unknown_columns_operators_and_non_numeric_sums_are_explained(t):
    with pytest.raises(TableError, match="unknown column"):
        ops.project(t, ["price"])
    with pytest.raises(TableError, match="unknown operator"):
        ops.exact_filter(t, [{"column": "vendor", "op": "~", "value": "A"}])
    with pytest.raises(TableError, match="non-numeric"):
        ops.aggregate(t, metrics=[{"fn": "sum", "column": "vendor"}])


def test_ragged_csv_rows_are_noted_not_silently_fixed():
    table = ops.from_csv("a,b\n1,2\n3\n")
    assert table.notes == ("1 row(s) had a different number of fields than the header",)
    assert table.rows[1] == {"a": "3", "b": None}


def test_equality_is_exact_for_text_and_numeric_for_numbers():
    table = ops.from_records([{"v": "Acme"}, {"v": "acme"}, {"v": "10.10"}, {"v": 10.1}])
    assert ops.exact_filter(table, [{"column": "v", "op": "=", "value": "Acme"}]).row_count == 1
    assert ops.exact_filter(table, [{"column": "v", "op": "=", "value": "10.1"}]).row_count == 2
    assert ops.distinct(table).row_count == 3
    assert ops.exact_filter(table, [{"column": "v", "op": "contains", "value": "ACME"}]
                            ).row_count == 2            # text search stays case-insensitive
