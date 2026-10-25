"""Best-effort diagnostics from the *final redacted model text* only.

These are evidence summaries, never execution/approval decisions. Missing counts stay
unknown; a missing source location is line 0, column None. At most 50 unique diagnostics
are returned. No subprocesses, files, imports of toolchains or network are involved.
"""

from __future__ import annotations

import re
from collections.abc import Iterator
from itertools import islice
from typing import Any

from .command_parts import simple_commands, unwrap

MAX_ERRORS = 50
MAX_MESSAGE = 2_000
_LOCATION = r"(?P<file>[^\n:]{1,1024}?):(?P<line>\d{1,8})(?::(?P<column>\d{1,8}))?"
_COMPILER = re.compile(_LOCATION + r":\s*(?:fatal )?error:\s*(?P<message>.*)")
_TRACE_LOCATION = re.compile(r"(?m)^" + _LOCATION + r": [^\n]+")
_ARROW = re.compile(r"(?:-->|❯)\s*" + _LOCATION)
_PYTEST_SUMMARY = re.compile(
    r"^[= ]*(?P<counts>\d{1,9} (?:passed|failed|errors?|skipped|xfailed|xpassed|deselected)"
    r"(?:, \d{1,9} (?:passed|failed|errors?|skipped|xfailed|xpassed|deselected))*) in [^\n]+$"
)
_COUNTS = re.compile(
    r"(?<!\d)(\d{1,9}) (passed|failed|errors?|skipped|xfailed|xpassed|deselected)\b"
)
_PYTEST_FAILURE = re.compile(r"(?m)^(?:FAILED|ERROR) ([^\n:]{1,1024})(?:::([^\n]{1,2000}))?$")
_PYTEST_HEADER = re.compile(r"(?m)^_{3,} (.+?) _{3,}$")
_PYTHON_LOCATION = re.compile(r'File "([^"\n]{1,1024})", line (\d{1,8}), in [^\n]+')
_JS_LOCATION = re.compile(r"\(([^\n()]{1,1024}):(\d{1,8}):(\d{1,8})\)")
_TSC = re.compile(r"([^\n]{1,1024})\((\d{1,8}),(\d{1,8})\): error (TS\d+): (.*)")
_STYLISH = re.compile(r"\s*(\d{1,8}):(\d{1,8})\s+error\s+(.+?)\s{2,}(\S+)\s*$")
_UNIX = re.compile(_LOCATION + r":\s*(?P<message>.*\[Error/[^\]]+\])")
_RUFF_CONCISE = re.compile(_LOCATION + r":\s*(?P<message>[A-Z]{1,4}\d{3,4} .*)")
_CARGO_COUNTS = re.compile(r"test result: (?:ok|FAILED)\. (\d{1,9}) passed; (\d{1,9}) failed;")
_XCTEST_COUNTS = re.compile(r"Executed (\d{1,9}) tests?, with (\d{1,9}) failures? ")
_SWIFT_COUNTS = re.compile(
    r"Test run with (\d{1,9}) tests?(?: in \d{1,9} suites?)? (passed|failed) after "
)


def _kind_for_words(words: list[str]) -> str | None:
    argv = unwrap(words)
    for _ in range(4):
        if not argv:
            return None
        name = argv[0].rsplit("/", 1)[-1]
        if name in {"poetry", "uv", "npm", "pnpm", "yarn"}:
            if len(argv) < 3 or argv[1] not in {"run", "exec"}:
                return None
            argv = argv[2:]
            if argv and argv[0] == "--":
                argv = argv[1:]
            continue
        if name == "npx":
            argv = argv[1:]
            continue
        if re.fullmatch(r"python(?:\d+(?:\.\d+)?)?", name):
            if len(argv) >= 3 and argv[1] == "-m":
                argv = argv[2:]
                continue
            return None
        if name in {"node", "nodejs"} and len(argv) >= 2 and not argv[1].startswith("-"):
            argv = argv[1:]
            continue
        if name in {"go", "cargo", "swift"}:
            action = next((word for word in argv[1:] if not word.startswith("-")), "")
            if action == "test":
                return name + "_test"
            return name + "_build" if name in {"cargo", "swift"} and action == "build" else None
        aliases = {
            "jest.js": "jest",
            "vitest.mjs": "vitest",
            "eslint.js": "eslint",
            "g++": "gcc",
            "clang++": "clang",
            "gmake": "make",
            "pytest-3": "pytest",
        }
        name = aliases.get(name, name)
        return (
            name
            if name
            in {
                "pytest",
                "unittest",
                "jest",
                "vitest",
                "tsc",
                "eslint",
                "mypy",
                "ruff",
                "gcc",
                "clang",
                "make",
            }
            else None
        )
    return None


def _detect(command: str, text: str) -> str | None:
    # Use the classifier's lexer so quoted arguments cannot become executable names.
    for words in reversed(simple_commands(command[:8000]) or []):
        if kind := _kind_for_words(words):
            return kind
    # Distinctive signatures. Searching fixed strings is linear in C; only matching
    # formats pay for diagnostic extraction. Wrappers such as npm test remain useful.
    probe = text if len(text) <= 32_768 else text[:8192] + "\n" + text[-8192:]
    signatures = (
        ("test result: ", "cargo_test"),
        ("Test run with ", "swift_test"),
        ("Test Suite 'All tests'", "swift_test"),
        ("short test summary info", "pytest"),
        ("test session starts", "pytest"),
        ("\nFAILED (failures=", "unittest"),
        ("Test Suites:", "jest"),
        ("Test Files ", "vitest"),
        ("=== RUN   ", "go_test"),
        ("make: *** [", "make"),
        ("gmake: *** [", "make"),
        ("error TS", "tsc"),
        ("[Error/", "eslint"),
        (" problems (", "eslint"),
        ("Success: no issues found", "mypy"),
        (" source file)", "mypy"),
        ("All checks passed!", "ruff"),
        ("error[E", "cargo_build"),
        ("Build complete!", "swift_build"),
    )
    for signature, kind in signatures:
        if signature in probe:
            return kind
    if re.search(r"(?m)^Ran \d+ tests? in ", probe):
        return "unittest"
    # Short footer probes distinguish quiet pytest/Ruff without scanning every line.
    tail = text[-8192:]
    if any(_PYTEST_SUMMARY.match(line) for line in tail.splitlines()):
        return "pytest"
    if "Found " in tail and re.search(r"\b[A-Z]{1,4}\d{3,4} ", text):
        return "ruff"
    if "error:" in text:
        return (
            "clang"
            if any(_COMPILER.fullmatch(line.strip()) for _, line in _lines(text, r"error:"))
            else None
        )
    return None


def _lines(text: str, token: str) -> Iterator[tuple[int, str]]:
    """Only materialise lines containing a diagnostic token, never a 1 MB line list."""
    end = -1
    for match in re.finditer(token, text):
        if match.start() < end:
            continue
        start = text.rfind("\n", 0, match.start()) + 1
        end = text.find("\n", match.end())
        if end == -1:
            end = len(text)
        # A pathological line is not a source location. Bound matching and messages.
        if match.start() - start > 4096:
            continue
        yield start, text[start : min(end, start + 8192)]


class _Errors:
    def __init__(self) -> None:
        self.values: list[dict[str, Any]] = []
        self._seen: set[tuple[str, int, int | None, str]] = set()

    def add(self, file: str, line: str | int, column: str | int | None, message: str) -> None:
        key = (
            file.strip(),
            int(line),
            int(column) if column is not None else None,
            message.strip()[:MAX_MESSAGE],
        )
        if len(self.values) < MAX_ERRORS and key not in self._seen:
            self._seen.add(key)
            self.values.append(dict(zip(("file", "line", "column", "message"), key, strict=True)))

    def match(self, match: re.Match[str]) -> None:
        self.add(match["file"], match["line"], match["column"], match["message"])

    @property
    def full(self) -> bool:
        return len(self.values) >= MAX_ERRORS


def _pytest(text: str, errors: _Errors) -> tuple[int | None, int | None]:
    counts = None
    for line in text[-8192:].splitlines():
        if match := _PYTEST_SUMMARY.match(line):
            counts = {name: int(count) for count, name in _COUNTS.findall(match["counts"])}
    if "FAILED " in text or "ERROR " in text:
        # Traceback locations belong to a failure heading, not to summary order (xdist
        # may reorder). Never attach a later test's line number to an earlier failure.
        locations: dict[tuple[str, str], tuple[str, str | None]] = {}
        details: dict[str, str] = {}
        headers = list(islice(_PYTEST_HEADER.finditer(text), 100))
        for i, header in enumerate(headers):
            stop = headers[i + 1].start() if i + 1 < len(headers) else len(text)
            collecting = header[1].startswith("ERROR collecting ")
            name = "" if collecting else re.sub(r"^ERROR at (?:setup|teardown) of ", "", header[1])
            prefix, bracket, params = name.partition("[")
            name = prefix.replace(".", "::") + bracket + params
            for location in _TRACE_LOCATION.finditer(text, header.end(), stop):
                locations[(location["file"], name)] = (location["line"], location["column"])
            if collecting:
                diagnostic_lines = re.findall(r"(?m)^E\s+([^\n]+)", text[header.end() : stop])
                if diagnostic_lines:
                    details[header[1].removeprefix("ERROR collecting ")] = diagnostic_lines[-1]
        for failure in _PYTEST_FAILURE.finditer(text):
            name, _, message = (failure[2] or "").partition(" - ")
            line_num, column = locations.get((failure[1], name), ("0", None))
            diagnostic = (
                name + (": " + message if message else "")
                if name
                else details.get(failure[1], "Collection error")
            )
            errors.add(failure[1], line_num, column, diagnostic)
            if errors.full:
                break
    return (
        (
            counts.get("passed", 0),
            counts.get("failed", 0) + counts.get("error", 0) + counts.get("errors", 0),
        )
        if counts is not None
        else (None, None)
    )


def _unittest(text: str, errors: _Errors) -> tuple[int | None, int | None]:
    details = text if "FAIL: " in text or "ERROR: " in text else ""
    for block in islice(
        re.finditer(r"(?ms)^(?:FAIL|ERROR): ([^\n]+)\n-+\n(.*?)(?=\n-+\n|\n=+\n|\Z)", details), 50
    ):
        locations = list(_PYTHON_LOCATION.finditer(block[2]))
        lines = block[2].strip().splitlines()
        message = f"{block[1]}: {lines[-1]}" if lines else block[1]
        if locations:
            errors.add(locations[-1][1], locations[-1][2], None, message)
        else:
            errors.add("", 0, None, message)
    tail = text[-8192:]
    ran = re.search(r"(?m)^Ran (\d{1,9}) tests? in ", tail)
    status = re.search(r"(?m)^(OK|FAILED)(?: \(([^\n]+)\))?$", tail)
    if not ran or not status:
        return None, None
    counters = {}
    for counter in (status[2] or "").split(","):
        if not counter:
            continue
        match = re.fullmatch(r"([a-z ]+)=(\d{1,9})", counter)
        if not match:
            return None, None
        counters[match[1].strip()] = int(match[2])
    failed = (
        counters.get("failures", 0)
        + counters.get("errors", 0)
        + counters.get("unexpected successes", 0)
    )
    passed = (
        int(ran[1]) - failed - counters.get("skipped", 0) - counters.get("expected failures", 0)
    )
    return max(0, passed), failed


def _javascript(kind: str, text: str, errors: _Errors) -> tuple[int | None, int | None]:
    marker = r"(?m)^  ● ([^\n]+)\n" if kind == "jest" else r"(?m)^ FAIL  ([^\n]+)\n"
    present = "  ● " in text if kind == "jest" else " FAIL  " in text
    headers = list(islice(re.finditer(marker, text if present else ""), 51))
    for i, header in enumerate(headers[:50]):
        stop = headers[i + 1].start() if i + 1 < len(headers) else len(text)
        block = text[header.end() : min(stop, header.end() + 16384)].strip()
        message = block.split("\n", 1)[0].strip()
        location = _JS_LOCATION.search(block) if kind == "jest" else _ARROW.search(block)
        if location:
            if kind == "jest":
                errors.add(location[1], location[2], location[3], f"{header[1]}: {message}")
            else:
                errors.add(
                    location["file"],
                    location["line"],
                    location["column"],
                    f"{header[1]}: {message}",
                )
        else:
            errors.add("", 0, None, f"{header[1]}: {message}")
    summaries = list(re.finditer(r"(?m)^\s*Tests:? +([^\n]+)$", text[-8192:]))
    if not summaries:
        return None, None
    if re.search(r"\d{10}", summaries[-1][1]):
        return None, None
    counts = {label: int(number) for number, label in _COUNTS.findall(summaries[-1][1])}
    return (counts.get("passed", 0), counts.get("failed", 0)) if counts else (None, None)


def _go(text: str, errors: _Errors) -> tuple[int | None, int | None]:
    for pos, line in _lines(text, r"\.go:\d"):
        if match := re.fullmatch(r"\s*" + _LOCATION + r":\s*(?P<message>.*)", line):
            start = text.rfind("=== RUN", 0, pos)
            end = text.find("\n", start) if start >= 0 else -1
            name = text[start + 7 : end].strip() if start >= 0 else ""
            errors.add(
                match["file"],
                match["line"],
                match["column"],
                (name + ": " if name else "") + match["message"],
            )
            if errors.full:
                break
    passed = text.count("\n--- PASS:") + int(text.startswith("--- PASS:"))
    failed = text.count("\n--- FAIL:") + int(text.startswith("--- FAIL:"))
    return (passed, failed) if passed or failed else (None, None)


def _rust(kind: str, text: str, errors: _Errors) -> tuple[int | None, int | None]:
    for pos, line in _lines(text, " panicked at "):
        panic = re.fullmatch(
            r"thread '([^'\n]{1,1024})' [^\n]{0,64}panicked at " + _LOCATION + r":", line
        )
        if panic:
            following = text.find("\n", pos)
            message = (
                text[following + 1 : following + 1 + MAX_MESSAGE].split("\n", 1)[0]
                if following >= 0
                else "panicked"
            )
            errors.add(panic["file"], panic["line"], panic["column"], f"{panic[1]}: {message}")
            if errors.full:
                break
    for pos, line in _lines(text, "error"):
        compiler_match = re.fullmatch(r"error(?:\[([^\]]+)\])?: (.+)", line)
        if not compiler_match:
            continue
        following = text.find("\n", pos) + 1
        if following == 0:
            continue
        location = _ARROW.match(text, following)
        if location is None:
            location = _ARROW.match(text, following + 1)  # cargo's single leading space
        if location:
            message = (compiler_match[1] + ": " if compiler_match[1] else "") + compiler_match[2]
            errors.add(location["file"], location["line"], location["column"], message)
            if errors.full:
                break
    counts = _CARGO_COUNTS.findall(text) if kind == "cargo_test" else []
    return (
        (sum(int(p) for p, _ in counts), sum(int(f) for _, f in counts)) if counts else (None, None)
    )


def _compiler(text: str, errors: _Errors) -> None:
    for _, line in _lines(text, r"error:"):
        if match := _COMPILER.fullmatch(line.strip()):
            errors.match(match)
            if errors.full:
                return


def _swift(kind: str, text: str, errors: _Errors) -> tuple[int | None, int | None]:
    _compiler(text, errors)
    for _, line in _lines(text, " recorded an issue at "):
        match = re.search(
            r"Test ([^\n]{1,1024}) recorded an issue at " + _LOCATION + r": ([^\n]+)", line
        )
        if match:
            errors.add(match["file"], match["line"], match["column"], f"{match[1]}: {match[5]}")
            if errors.full:
                break
    if kind != "swift_test":
        return None, None
    xc = _XCTEST_COUNTS.findall(text)
    st = _SWIFT_COUNTS.findall(text)
    if not xc and not st:
        return None, None
    total, failures = map(int, xc[-1]) if xc else (0, 0)
    if failures:
        cases = re.findall(r"Test Case '[^\n]+' (passed|failed) \(", text)
        if len(cases) != total:
            return None, None
        failures = cases.count("failed")
    if st:
        st_total = int(st[-1][0])
        if st[-1][1] == "passed":
            st_failures = 0
        else:
            # One test can produce multiple issues. Count terminal test outcomes, never
            # the issue count; if selection removed them the count remains unknown.
            failed = re.findall(r"(?m)^✘ Test (?!run with )[^\n]+ failed after ", text)
            passed = re.findall(r"(?m)^✔ Test (?!run with )[^\n]+ passed after ", text)
            if len(failed) + len(passed) != st_total:
                return None, None
            st_failures = len(failed)
        total += st_total
        failures += st_failures
    return max(0, total - failures), failures


def _lint(kind: str, text: str, errors: _Errors) -> None:
    if kind == "mypy":
        _compiler(text, errors)
        return
    if kind == "tsc":
        for _, line in _lines(text, r"error TS"):
            if match := _TSC.fullmatch(line):
                errors.add(match[1], match[2], match[3], f"{match[4]}: {match[5]}")
                if errors.full:
                    return
    if kind == "eslint":
        token = r"\[Error/" if "[Error/" in text else "error"
        for pos, line in _lines(text, token):
            if match := _UNIX.fullmatch(line.strip()):
                errors.match(match)
            elif match := _STYLISH.fullmatch(line):
                previous = text[max(0, pos - 8192) : pos].splitlines()
                file = next((v.strip() for v in reversed(previous) if v and not v[0].isspace()), "")
                errors.add(file, match[1], match[2], f"{match[3]} [{match[4]}]")
            if errors.full:
                return
    if kind == "ruff":
        # Both Ruff formats have a literal locator. Avoid a word-boundary/code regex
        # at every byte of a huge log; validate the full diagnostic only at locators.
        token = " --> " if " --> " in text else ": "
        for pos, line in _lines(text, re.escape(token)):
            if match := _RUFF_CONCISE.fullmatch(line.strip()):
                errors.match(match)
            else:
                previous_start = text.rfind("\n", 0, max(0, pos - 1)) + 1
                message = text[previous_start:pos].strip()
                location = _ARROW.search(line) if re.match(r"[A-Z]{1,4}\d{3,4} ", message) else None
                if location:
                    errors.add(location["file"], location["line"], location["column"], message)
            if errors.full:
                return


def parse_tool_output(command: str, text: str, exit_code: int | None) -> dict[str, Any] | None:
    """Return a bounded summary, or None when neither command nor output is recognised."""
    kind = _detect(command, text)
    if kind is None:
        return None
    errors = _Errors()
    passed: int | None = None
    failed: int | None = None
    if kind == "pytest":
        passed, failed = _pytest(text, errors)
    elif kind == "unittest":
        passed, failed = _unittest(text, errors)
    elif kind in {"jest", "vitest"}:
        passed, failed = _javascript(kind, text, errors)
    elif kind == "go_test":
        passed, failed = _go(text, errors)
    elif kind in {"cargo_test", "cargo_build"}:
        passed, failed = _rust(kind, text, errors)
    elif kind in {"swift_test", "swift_build"}:
        passed, failed = _swift(kind, text, errors)
    elif kind in {"mypy", "tsc", "eslint", "ruff"}:
        _lint(kind, text, errors)
    else:
        _compiler(text, errors)
        if kind == "make" and "*** [" in text:
            for _, line in _lines(text, r"(?:g?make)(?:\[\d+\])?: \*\*\* "):
                errors.add("", 0, None, line.partition("*** ")[2])
                if errors.full:
                    break
    counts = (
        f"{passed} passed, {failed} failed"
        if passed is not None and failed is not None
        else "counts unavailable"
    )
    summary = f"{kind}: {counts}; {len(errors.values)} diagnostics shown; exit {exit_code}"
    return dict(kind=kind, passed=passed, failed=failed, errors=errors.values, summary=summary)
