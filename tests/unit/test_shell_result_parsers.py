"""Expected results are hand-reviewed against actual, versioned tool captures."""

from __future__ import annotations

import hashlib
import json
import statistics
import time
from pathlib import Path

import pytest

from agent_host.adapters.tools.shell.result_parsers import parse_tool_output

FIXTURES = Path(__file__).parents[1] / "fixtures/shell/tool_outputs"
CAPTURES = json.loads((FIXTURES / "captures.json").read_text())


def error(file: str, line: int, column: int | None, message: str) -> dict:
    return dict(file=file, line=line, column=column, message=message)


PYTEST_ERROR = error("test_example.py", 5, None, "test_wrong: assert (1 + 1) == 3")
C_ERROR = error("example.c", 1, 25, "use of undeclared identifier 'missing_symbol'")
RUFF_ERROR = error("example.py", 1, 7, "F821 Undefined name `undefined_name`")
FAILURES = {
    "pytest": [PYTEST_ERROR],
    "pytest_quiet": [PYTEST_ERROR],
    "pytest_xdist": [PYTEST_ERROR],
    "unittest": [
        error(
            "/fixture/unittest_fail/test_example.py",
            7,
            None,
            "test_wrong (test_example.Example.test_wrong): AssertionError: 2 != 3",
        )
    ],
    "jest": [
        error(
            "example.test.js", 2, 35, "wrong: expect(received).toBe(expected) // Object.is equality"
        )
    ],
    "vitest": [
        error(
            "example.test.js",
            3,
            35,
            "example.test.js > wrong: AssertionError: expected 2 to be 3 // Object.is equality",
        )
    ],
    "go_test": [error("example_test.go", 4, None, "TestWrong: wrong sum")],
    "cargo_test": [error("src/lib.rs", 6, 18, "tests::wrong: assertion `left == right` failed")],
    "cargo_build": [error("src/main.rs", 1, 31, "E0308: mismatched types")],
    "swift_build": [
        error(
            "/fixture/swift_build_fail/Sources/Fixture/main.swift",
            1,
            18,
            "cannot convert value of type 'String' to specified type 'Int'",
        )
    ],
    "swift_xctest": [
        error(
            "/fixture/swift_xctest_fail/Tests/FixtureTests/ExampleTests.swift",
            5,
            None,
            '-[FixtureTests.ExampleTests testWrong] : XCTAssertEqual failed: ("2") is not equal to ("3")',
        )
    ],
    "swift_testing": [
        error("ExampleTests.swift", 4, 22, "wrong(): Expectation failed: add(1, 1) == 3")
    ],
    "tsc": [error("example.ts", 1, 7, "TS2322: Type 'number' is not assignable to type 'string'.")],
    "eslint_stylish": [
        error(
            "/fixture/eslint_stylish_fail/example.js",
            1,
            7,
            "'unused' is assigned a value but never used [no-unused-vars]",
        ),
        error(
            "/fixture/eslint_stylish_fail/example.js", 2, 1, "'missing' is not defined [no-undef]"
        ),
    ],
    "eslint_unix": [
        error(
            "/fixture/eslint_unix_fail/example.js",
            1,
            7,
            "'unused' is assigned a value but never used. [Error/no-unused-vars]",
        ),
        error(
            "/fixture/eslint_unix_fail/example.js",
            2,
            1,
            "'missing' is not defined. [Error/no-undef]",
        ),
    ],
    "mypy": [
        error(
            "example.py",
            1,
            14,
            'Incompatible types in assignment (expression has type "str", variable has type "int")  [assignment]',
        )
    ],
    "ruff": [RUFF_ERROR],
    "ruff_concise": [RUFF_ERROR],
    "clang": [C_ERROR],
    "gcc": [C_ERROR],
    "make": [C_ERROR, error("", 0, None, "[all] Error 1")],
}
KINDS = {
    "pytest_quiet": "pytest",
    "pytest_xdist": "pytest",
    "swift_xctest": "swift_test",
    "swift_testing": "swift_test",
    "eslint_stylish": "eslint",
    "eslint_unix": "eslint",
    "ruff_concise": "ruff",
}
RUNNERS = {"pytest", "unittest", "jest", "vitest", "go_test", "cargo_test", "swift_test"}


def test_documented_structured_fixture_is_a_real_parse() -> None:
    expected = json.loads((FIXTURES.parent / "protocol/shell_structured.json").read_text())
    text = (FIXTURES / "pytest_quiet_fail.txt").read_text()
    assert parse_tool_output("pytest -q", text, 1) == expected


@pytest.mark.parametrize("name", sorted(CAPTURES))
def test_real_capture(name: str) -> None:
    capture = CAPTURES[name]
    text = (FIXTURES / f"{name}.txt").read_text()
    assert hashlib.sha256(text.encode()).hexdigest() == capture["text_sha256"]
    result = parse_tool_output(capture["command"], text, capture["exit_code"])
    assert result is not None
    if name == "pytest_two_fail":
        expected = (
            "pytest",
            0,
            2,
            [
                error("test_example.py", 2, None, "test_first: assert 1 == 2"),
                error("test_example.py", 5, None, "test_second: assert 3 == 4"),
            ],
        )
    elif name == "pytest_collection_error":
        expected = (
            "pytest",
            0,
            1,
            [
                error(
                    "test_example.py",
                    1,
                    None,
                    "ModuleNotFoundError: No module named 'codex_missing_fixture_module'",
                )
            ],
        )
    elif name == "pytest_setup_error":
        expected = (
            "pytest",
            0,
            1,
            [error("test_example.py", 5, None, "test_use: RuntimeError: fixture setup failed")],
        )
    else:
        variant, state = name.rsplit("_", 1)
        kind = KINDS.get(variant, variant)
        fail = state == "fail"
        expected = (
            kind,
            int(not fail) + 1 if kind in RUNNERS else None,
            int(fail) if kind in RUNNERS else None,
            FAILURES[variant] if fail else [],
        )
    assert (result["kind"], result["passed"], result["failed"], result["errors"]) == expected
    assert result["summary"] and len(result["summary"]) <= 200
    assert set(result) == {"kind", "passed", "failed", "errors", "summary"}


@pytest.mark.parametrize(
    ("command", "kind"),
    [
        ("poetry run pytest -q", "pytest"),
        ("uv run python -m unittest", "unittest"),
        ("cd '/a project' && .venv/bin/python3.13 -m pytest", "pytest"),
        ("PYTHONDONTWRITEBYTECODE=1 python -m pytest", "pytest"),
        ("npm exec -- vitest run", "vitest"),
        ("npx jest --runInBand", "jest"),
        ("env CI=1 cargo test --offline", "cargo_test"),
        ("swift test", "swift_test"),
    ],
)
def test_command_detection(command: str, kind: str) -> None:
    assert parse_tool_output(command, "", 0)["kind"] == kind


@pytest.mark.parametrize(
    "command",
    ["echo pytest", "cat cargo", "printf 'swift test'", "echo 'jest; pytest'", "unknown", ""],
)
def test_unknown_output_is_not_invented(command: str) -> None:
    assert parse_tool_output(command, "nothing to diagnose\n", 0) is None


@pytest.mark.parametrize(
    "name",
    [
        "pytest_quiet_fail",
        "unittest_fail",
        "jest_fail",
        "vitest_fail",
        "go_test_fail",
        "cargo_test_fail",
        "swift_testing_fail",
        "tsc_fail",
        "eslint_stylish_fail",
        "mypy_fail",
        "ruff_fail",
        "make_fail",
    ],
)
def test_recognise_output_from_wrapped_tool(name: str) -> None:
    text = (FIXTURES / f"{name}.txt").read_text()
    direct = parse_tool_output(CAPTURES[name]["command"], text, 1)
    assert parse_tool_output("./ci-check.sh", text, 1) == direct


def test_known_command_wins_over_output_signature() -> None:
    text = (FIXTURES / "clang_fail.txt").read_text()
    assert parse_tool_output("make", text, 2)["kind"] == "make"


def test_empty_unittest_traceback_cannot_lose_the_command_result() -> None:
    text = "FAIL: test_empty\n------\n\n------\nRan 1 test in 1s\nFAILED (failures=1)\n"
    result = parse_tool_output("python -m unittest", text, 1)
    assert result["errors"] == [error("", 0, None, "test_empty")]


def test_orphan_rust_error_does_not_reuse_an_unrelated_location() -> None:
    result = parse_tool_output("cargo build", "--> unrelated.rs:99:2\nerror: orphan", 1)
    assert result["errors"] == []


def test_pytest_class_method_keeps_its_own_source_location() -> None:
    text = (
        "_______ TestExample.test_wrong _______\n"
        "test_example.py:4: AssertionError\n"
        "FAILED test_example.py::TestExample::test_wrong - bad\n1 failed in 1s\n"
    )
    result = parse_tool_output("pytest", text, 1)
    assert result["errors"] == [error("test_example.py", 4, None, "TestExample::test_wrong: bad")]


@pytest.mark.parametrize(
    ("command", "text"),
    [
        ("swift test", "Test x " * 4000),
        ("cargo test", "thread 'x' " * 2800),
    ],
    ids=["swift", "rust"],
)
def test_unterminated_diagnostic_tokens_have_bounded_cpu(command: str, text: str) -> None:
    start = time.process_time_ns()
    result = parse_tool_output(command, text, 1)
    elapsed_ms = (time.process_time_ns() - start) / 1_000_000
    assert result["errors"] == []
    assert elapsed_ms <= 5, elapsed_ms


def test_unknown_counts_are_null_and_missing_location_is_explicit() -> None:
    result = parse_tool_output("pytest", "FAILED example.py::test_lost - assertion failed\n", 1)
    assert result["passed"] is None and result["failed"] is None
    assert result["errors"] == [error("example.py", 0, None, "test_lost: assertion failed")]


def test_no_counts_from_source_or_progress_lines() -> None:
    text = "src/tests.py:10: print('999 passed, 111 failed in 2s')\ncollecting tests\n"
    result = parse_tool_output("pytest", text, None)
    assert result["passed"] is None and result["failed"] is None


def test_errors_are_bounded_and_deduplicated() -> None:
    text = "a.c:2:3: error: same\n" * 100 + "".join(
        f"src/{i}.c:1:2: error: broken {i}\n" for i in range(1000)
    )
    errors = parse_tool_output("clang -c *.c", text, 1)["errors"]
    assert len(errors) == 50
    assert errors[:2] == [error("a.c", 2, 3, "same"), error("src/0.c", 1, 2, "broken 0")]


@pytest.mark.parametrize("suites", ["", " in 0 suites", " in 1 suite"])
def test_swift_issue_count_is_not_failed_test_count(suites: str) -> None:
    text = "✘ Test first() failed after 0.1 seconds with 3 issues.\n" + (
        "✔ Test second() passed after 0.1 seconds.\n"
        f"✘ Test run with 2 tests{suites} failed after 0.1 seconds with 3 issues.\n"
    )
    result = parse_tool_output("swift test", text, 1)
    assert (result["passed"], result["failed"]) == (1, 1)


@pytest.mark.parametrize("count", [1, 7])
@pytest.mark.parametrize("suites", ["", " in 0 suites", " in 1 suite"])
def test_swift_success_summary_with_or_without_suites(count: int, suites: str) -> None:
    noun = "test" if count == 1 else "tests"
    text = f"✔ Test run with {count} {noun}{suites} passed after 12.275 seconds.\n"
    result = parse_tool_output("swift test", text, 0)
    assert (result["passed"], result["failed"]) == (count, 0)


def test_swift_summary_without_suite_or_test_outcomes_keeps_failures_unknown() -> None:
    result = parse_tool_output(
        "swift test", "✘ Test run with 2 tests failed after 1s with 3 issues.\n", 1
    )
    assert (result["passed"], result["failed"]) == (None, None)


def test_xctest_assertion_count_is_not_failed_test_count() -> None:
    text = (
        "Test Case '-[Fixture.Example first]' failed (0.001 seconds).\n"
        "Test Case '-[Fixture.Example second]' passed (0.001 seconds).\n"
        "Executed 2 tests, with 3 failures (0 unexpected) in 0.1 seconds\n"
    )
    result = parse_tool_output("swift test", text, 1)
    assert (result["passed"], result["failed"]) == (1, 1)


def test_unittest_errors_skips_and_failures_are_not_passes() -> None:
    result = parse_tool_output(
        "python -m unittest", "Ran 7 tests in 1.0s\nFAILED (failures=2, errors=1, skipped=2)\n", 1
    )
    assert (result["passed"], result["failed"]) == (2, 3)


@pytest.mark.parametrize(
    ("command", "template"),
    [
        ("pytest", "{n} passed in 1s\n"),
        ("python -m unittest", "Ran 2 tests in 1s\nFAILED (errors={n})\n"),
        ("jest", "Tests: {n} failed, 0 passed, 2 total\n"),
        ("cargo test", "test result: FAILED. 1 passed; {n} failed;\n"),
        ("swift test", "Executed {n} tests, with 1 failure (0 unexpected) in 1s\n"),
    ],
)
def test_malformed_huge_counts_do_not_crash_or_invent_counts(command: str, template: str) -> None:
    result = parse_tool_output(command, template.format(n="9" * 5000), 1)
    assert result["passed"] is None and result["failed"] is None


@pytest.mark.parametrize(
    "command",
    [
        "clang -c huge.c",
        "pytest -q",
        "python -m unittest",
        "jest",
        "vitest",
        "go test",
        "cargo test",
        "cargo build",
        "swift test",
        "swift build",
        "tsc",
        "eslint",
        "mypy",
        "ruff check",
        "make",
        "./unknown-check",
    ],
)
@pytest.mark.parametrize("shape", ["normal", "single_line"])
def test_one_megabyte_cpu_budget(command: str, shape: str) -> None:
    text = (
        ("building object 1234567890\n" * 42_000)[:1_000_000]
        if shape == "normal"
        else "x" * 1_000_000
    ) + "\nexample.c:1:2: error: buried\n"
    samples = []
    for _ in range(9):
        start = time.process_time_ns()
        parse_tool_output(command, text, 1)
        samples.append((time.process_time_ns() - start) / 1_000_000)
    assert statistics.median(samples) <= 5, samples
