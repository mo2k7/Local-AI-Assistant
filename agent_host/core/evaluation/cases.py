"""M11's benchmark cases (spec §24): the task families, each with fixture files and deterministic
checks on the final answer (never a model judge). Every arm and trial sees the same inputs.

The benchmark can't approve cards (it has no owner at a screen per call), so every case is
read-only inside the folder it is granted; "coding and file edits" is covered as code reading,
and the report says so.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Final, Literal

Family = Literal["novel_reasoning", "long_document_synthesis", "coding_and_file_edits",
                 "recurring_reports", "changed_input_refreshes", "conversational_followups",
                 "long_running_tool_workflows", "interrupted_and_recovered_runs"]
FAMILIES: Final[tuple[Family, ...]] = (
    "novel_reasoning", "long_document_synthesis", "coding_and_file_edits", "recurring_reports",
    "changed_input_refreshes", "conversational_followups", "long_running_tool_workflows",
    "interrupted_and_recovered_runs")
Mode = Literal["chat", "interrupted_run"]


@dataclass(frozen=True)
class Check:
    name: str
    test: Callable[[str], bool]


@dataclass(frozen=True)
class Grade:
    passed: bool
    checks: tuple[tuple[str, bool], ...]

    @property
    def coverage(self) -> float:
        return sum(ok for _, ok in self.checks) / len(self.checks) if self.checks else 0.0


@dataclass(frozen=True)
class BenchmarkCase:
    case_id: str
    family: Family
    title: str
    turns: tuple[str, ...]                       # the owner's messages, in one chat
    checks: tuple[Check, ...]                    # all must hold on the final answer
    files: Mapping[str, str] = field(default_factory=dict)
    mode: Mode = "chat"
    workload: Literal["cold", "warm"] = "cold"
    follows: str = ""                            # runs right after this case, same backend
    changes: Mapping[str, str] = field(default_factory=dict)   # files rewritten before it
    est_calls: int = 2                           # for the plan's estimate only
    est_input_tokens: int = 6_000                # per call
    est_output_tokens: int = 600                 # per call, thinking included
    note: str = ""

    def grade(self, answer: str) -> Grade:
        checks = tuple((check.name, bool(check.test(answer))) for check in self.checks)
        return Grade(all(ok for _, ok in checks), checks)


def contains(*options: str) -> Check:
    """Any one spelling, case-insensitive, ignoring thousands separators and spaces in numbers."""
    def test(answer: str) -> bool:
        flat = _flat(answer)
        return any(_flat(option) in flat for option in options)
    return Check(f"mentions {options[0]!r}", test)


def number_near(label: str, value: Decimal, *, tolerance: Decimal = Decimal("0.005")) -> Check:
    """Some number in the answer equals ``value`` (within ``tolerance``)."""
    def test(answer: str) -> bool:
        for raw in re.findall(r"-?\d[\d,]*(?:\.\d+)?", _flat(answer)):
            try:
                if abs(Decimal(raw.replace(",", "")) - value) <= tolerance:
                    return True
            except ArithmeticError:
                continue
        return False
    return Check(f"{label} = {value}", test)


def _flat(text: str) -> str:
    text = text.lower().replace(" ", " ").replace(" ", " ")
    text = re.sub(r"(?<=\d)[,\s](?=\d{3}\b)", "", text)
    return re.sub(r"\s+", " ", text)


# -- fixture files (deterministic) --------------------------------------------------------

def _report_md() -> str:
    filler = ("The steering group reviewed supplier timelines, staffing and the testing plan. "
              "No decision in this section changes the schedule or the budget. ") * 6
    parts = [f"## Section {n}\n\n{filler}\n" for n in range(1, 31)]
    parts[7] += "\nThe project lead for Heron is Dana Okafor.\n"
    parts[18] += "\nThe approved budget is 418,250 EUR, fixed for the year.\n"
    parts[26] += "\nProject Heron launches on 14 March 2027.\n"
    return "# Project Heron status\n\n" + "\n".join(parts)


_REGIONS: Final = ("North", "South", "East", "West")


def _sales_rows(changed: bool = False) -> list[tuple[str, str, int]]:
    rows = []
    for month in range(1, 11):
        for index, region in enumerate(_REGIONS):
            rows.append((region, f"2026-{month:02d}", 1_000 + month * 37 + index * 211))
    if changed:
        rows[0] = ("North", "2026-01", 9_999)          # was 1037
        rows[5] = ("South", "2026-02", 50)             # was 1285
    return rows


def _sales_csv(changed: bool = False) -> str:
    lines = ["region,month,amount"] + [f"{r},{m},{a}" for r, m, a in _sales_rows(changed)]
    return "\n".join(lines) + "\n"


def sales_totals(changed: bool = False) -> dict[str, int]:
    totals: dict[str, int] = {}
    for region, _, amount in _sales_rows(changed):
        totals[region] = totals.get(region, 0) + amount
    return totals


_TEMPS: Final = (14, 19, 11, 23, 17, 9, 21, 16, 25, 12)


def _day_notes() -> dict[str, str]:
    return {f"notes/day{n:02d}.txt": f"Day {n} field notes\nsite: ridge {n % 3}\n"
            f"temperature: {temp}\nwind: {(n * 7) % 30} km/h\n"
            for n, temp in enumerate(_TEMPS, start=1)}


_CALC_PY: Final = '''def total(values):
    """Sum of the values."""
    result = 0
    for value in values[1:]:
        result += value
    return result
'''

# -- the cases ----------------------------------------------------------------------------

REPORT_PROMPT: Final = ("Using sales.csv in the benchmark folder, give the total amount per region "
                        "as a table, exact to the unit.")


def _region_checks(changed: bool) -> tuple[Check, ...]:
    return tuple(number_near(f"{region} total", Decimal(total))
                 for region, total in sales_totals(changed).items())


CASES: Final[tuple[BenchmarkCase, ...]] = (
    BenchmarkCase(
        "reasoning-train", "novel_reasoning", "Arrival time across a layover",
        ("A train leaves at 09:40 and arrives at 13:05. After a 25 minute layover the second "
         "leg takes 2 hours 50 minutes. When does the second leg arrive? Answer as HH:MM.",),
        (contains("16:20"),), est_calls=1, est_input_tokens=3_000, est_output_tokens=800),
    BenchmarkCase(
        "document-heron", "long_document_synthesis", "Three facts buried in a long report",
        ("Read report.md in the benchmark folder. What is Heron's launch date, its approved "
         "budget, and who leads it?",),
        (contains("14 March 2027", "March 14, 2027", "2027-03-14"),
         number_near("budget", Decimal(418_250)), contains("Okafor")),
        files={"report.md": _report_md()}, est_calls=3, est_input_tokens=14_000),
    BenchmarkCase(
        "code-calc", "coding_and_file_edits", "Find the bug by reading code",
        ("Read calc.py in the benchmark folder. What does total([3, 4, 5]) return as written, "
         "and what one change fixes it? Don't edit the file.",),
        (number_near("result as written", Decimal(9)), contains("values[1:]", "[1:]", "skips")),
        files={"calc.py": _CALC_PY}, est_calls=3,
        note="Edits need the owner's approval card, so the unattended suite reads code only."),
    BenchmarkCase(
        "report-cold", "recurring_reports", "Totals per region (first run)",
        (REPORT_PROMPT,), _region_checks(False), files={"sales.csv": _sales_csv()},
        est_calls=3, est_input_tokens=8_000),
    BenchmarkCase(
        "report-warm", "recurring_reports", "Totals per region (same data again)",
        (REPORT_PROMPT,), _region_checks(False), files={"sales.csv": _sales_csv()},
        workload="warm", follows="report-cold", est_calls=3, est_input_tokens=8_000),
    BenchmarkCase(
        "report-changed", "changed_input_refreshes", "Totals after two rows changed",
        (REPORT_PROMPT,), _region_checks(True), files={"sales.csv": _sales_csv()},
        changes={"sales.csv": _sales_csv(changed=True)}, workload="warm",
        follows="report-warm", est_calls=3, est_input_tokens=8_000),
    BenchmarkCase(
        "followup-porto", "conversational_followups", "A detail from earlier in the chat",
        ("For this chat: my favourite city is Porto and I travel in May.",
         "Suggest one museum in my favourite city, in one line.",
         "Which month did I say I travel? One word."),
        (contains("May"),), est_calls=3, est_input_tokens=4_000, est_output_tokens=300),
    BenchmarkCase(
        "workflow-temps", "long_running_tool_workflows", "Ten files, one answer",
        ("Read every file in the notes folder of the benchmark folder. Which day was warmest "
         "and which was coldest, with their temperatures?",),
        (number_near("highest", Decimal(25)), number_near("lowest", Decimal(9)),
         contains("day 9", "day09", "day 09"), contains("day 6", "day06", "day 06")),
        files=_day_notes(), est_calls=12, est_input_tokens=9_000, est_output_tokens=400),
    BenchmarkCase(
        "recovered-temps", "interrupted_and_recovered_runs", "Stopped after a step, then resumed",
        ("Read every file in the notes folder of the benchmark folder and give the average "
         "temperature to one decimal place.",),
        (number_near("average", Decimal("16.7"), tolerance=Decimal("0.05")),),
        files=_day_notes(), mode="interrupted_run", est_calls=13, est_input_tokens=9_000,
        est_output_tokens=400),
)
CASE_BY_ID: Final = {case.case_id: case for case in CASES}
