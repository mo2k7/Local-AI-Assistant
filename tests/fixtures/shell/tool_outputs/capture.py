"""Opt-in fixture capture from isolated tools; never runs during pytest collection.

Usage: poetry run python -m tests.fixtures.shell.tool_outputs.capture TOOLCHAIN_ROOT
The root is prepared separately; capture performs no downloads or installations.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shlex
import signal
import subprocess
import tempfile
from pathlib import Path

from agent_host.adapters.tools.shell.redact import redact

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[3]


def capture(tools: Path, only: set[str]) -> None:
    native_temp = Path(
        subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip()
    ).resolve()
    work = Path(tempfile.mkdtemp(prefix="codex-tool-fixtures-", dir=native_temp)).resolve()
    developer = Path(subprocess.check_output(["/usr/bin/xcode-select", "-p"], text=True).strip())
    xcode_bin = developer / "Toolchains/XcodeDefault.xctoolchain/usr/bin"
    prefix = tools / "installed"
    py = tools / "python/.venv/bin/python"
    node = prefix / "node/bin/node"
    npm = tools / "js/node_modules"
    env = json.loads((tools / "environment.json").read_text())
    for directory in ("home", "tmp", "cache", "config", "security", "modules"):
        (work / directory).mkdir(mode=0o700)
    env.update(
        HOME=str(work / "home"),
        CFFIXED_USER_HOME=str(work / "home"),
        TMPDIR=str(work / "tmp") + "/",
        DIRHELPER_USER_DIR_SUFFIX=str((work / "tmp").relative_to(native_temp)) + "/",
        PATH=f"{xcode_bin}:{developer}/usr/bin:{prefix}/node/bin:{prefix}/rust/bin:{prefix}/go/bin:/usr/bin:/bin",
        SDKROOT=str(developer / "Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"),
        GOROOT=str(prefix / "go"),
        GOCACHE=str(work / "cache/go"),
        GOMODCACHE=str(work / "cache/gomod"),
        GOPROXY="off",
        GOSUMDB="off",
        GOTOOLCHAIN="local",
        CARGO_HOME=str(work / "cache/cargo"),
        CARGO_NET_OFFLINE="true",
        CARGO_TERM_COLOR="never",
        CLANG_MODULE_CACHE_PATH=str(work / "modules"),
        SWIFTPM_MODULECACHE_OVERRIDE=str(work / "modules"),
        XDG_CACHE_HOME=str(work / "cache"),
        NO_COLOR="1",
        TERM="dumb",
        CLICOLOR="0",
        CI="1",
        PYTEST_DISABLE_PLUGIN_AUTOLOAD="1",
        PYTEST_ADDOPTS="",
        PIP_NO_INDEX="1",
        MYPY_CACHE_DIR=str(work / "cache/mypy"),
        RUFF_CACHE_DIR=str(work / "cache/ruff"),
        DEVELOPER_DIR=str(developer),
    )
    profile = (
        "(version 1)(allow default)(deny network*)(deny file-write*)"
        f'(allow file-write* (subpath "{work}"))(allow file-write* (literal "/dev/null"))'
        '(deny file-read* (subpath "/Users/muhammadabdullah"))'
        f'(allow file-read* (subpath "{REPO}"))'
        '(allow file-read-metadata (literal "/Users/muhammadabdullah") '
        '(literal "/Users/muhammadabdullah/Developer"))'
        '(deny mach-lookup (global-name "com.apple.securityd"))'
    )
    manifest_path = HERE / "captures.json"
    manifest = json.loads(manifest_path.read_text()) if only and manifest_path.exists() else {}

    def normalize(text: str) -> str:
        return (
            text.replace(str(work), "/fixture")
            .replace(str(tools), "/tools")
            .replace(str(REPO), "/repo")
        )

    def run(command: list[str], cwd: Path, timeout: int = 180) -> tuple[int, bytes]:
        proc = subprocess.Popen(
            ["/usr/bin/sandbox-exec", "-p", profile, *command],
            cwd=cwd,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            output, _ = proc.communicate(timeout=timeout)
        except BaseException:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise
        finally:
            if proc.stdout:
                proc.stdout.close()
        return proc.returncode, output

    def case(
        name: str,
        command: list[str | Path],
        files: dict[str, str],
        expected: int,
        links: tuple[str, ...] = (),
    ) -> None:
        if only and name not in only:
            return
        cwd = work / name
        cwd.mkdir()
        for filename, content in files.items():
            target = cwd / filename
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content)
        for package in links:
            link = cwd / "node_modules" / package
            link.parent.mkdir(parents=True, exist_ok=True)
            link.symlink_to(npm / package, target_is_directory=True)
        argv = [str(arg) for arg in command]
        code, raw = run(argv, cwd)
        text = normalize(redact(raw.decode("utf-8", "replace")))
        text = "\n".join(line.rstrip(" \t") for line in text.split("\n")).rstrip("\n")
        if text:
            text += "\n"
        # Save even a bad capture separately for diagnosis; it is not a fixture.
        (work / f"{name}.raw.log").write_bytes(raw)
        if code != expected:
            raise RuntimeError(f"{name}: exit {code}, expected {expected}\n{text[-5000:]}")
        (HERE / f"{name}.txt").write_text(text)
        manifest[name] = {
            "command": normalize(shlex.join(argv)),
            "exit_code": code,
            "raw_sha256": hashlib.sha256(raw).hexdigest(),
            "text_sha256": hashlib.sha256(text.encode()).hexdigest(),
            "files": files,
            "module_links": list(links),
        }
        manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
        print(json.dumps({"captured": name, "exit": code, "bytes": len(raw)}), flush=True)

    versions = {}
    version_commands = {
        "python": [py, "--version"],
        "pytest": [py, "-m", "pytest", "--version"],
        "go": [prefix / "go/bin/go", "version"],
        "rustc": [prefix / "rust/bin/rustc", "--version"],
        "cargo": [prefix / "rust/bin/cargo", "--version"],
        "node": [node, "--version"],
        "swift": [xcode_bin / "swift", "--version"],
        "clang": [xcode_bin / "clang", "--version"],
        "gcc": ["gcc", "--version"],
        "make": ["make", "--version"],
        "mypy": [REPO / ".venv/bin/python", "-m", "mypy", "--version"],
        "ruff": [REPO / ".venv/bin/ruff", "--version"],
    }
    for name, command in version_commands.items():
        code, output = run([str(arg) for arg in command], work)
        if code:
            raise RuntimeError(f"{name} version failed: {output.decode(errors='replace')}")
        versions[name] = normalize(output.decode())
    (HERE / "versions.json").write_text(
        json.dumps(
            {
                "tools": versions,
                "downloads": json.loads((tools / "download-plan.json").read_text()),
                "capture": "local fixtures; sandbox denies network and writes outside the temporary capture root",
            },
            indent=2,
        )
        + "\n"
    )
    (tools / "last-capture-workdir").write_text(str(work))

    for failed in (False, True):
        suffix = "fail" if failed else "pass"
        target = 3 if failed else 2
        pytest_files = {
            "test_example.py": f"def test_correct():\n    assert 1 + 1 == 2\n\ndef test_wrong():\n    assert 1 + 1 == {target}\n",
            "pytest.ini": "[pytest]\n",
        }
        for variant, flags in (
            ("pytest", ["-v"]),
            ("pytest_quiet", ["-q"]),
            ("pytest_xdist", ["-q", "-p", "xdist.plugin", "-n", "2"]),
        ):
            case(
                f"{variant}_{suffix}",
                [py, "-m", "pytest", "--color=no", "-c", "pytest.ini", *flags],
                pytest_files,
                int(failed),
            )
        case(
            f"unittest_{suffix}",
            [py, "-m", "unittest", "-v", "test_example"],
            {
                "test_example.py": "import unittest\n\nclass Example(unittest.TestCase):\n"
                "    def test_correct(self):\n        self.assertEqual(1 + 1, 2)\n"
                f"    def test_wrong(self):\n        self.assertEqual(1 + 1, {target})\n",
            },
            int(failed),
        )
        js_test = f"test('correct', () => expect(1 + 1).toBe(2));\ntest('wrong', () => expect(1 + 1).toBe({target}));\n"
        case(
            f"jest_{suffix}",
            [
                node,
                npm / "jest/bin/jest.js",
                "--runInBand",
                "--config",
                '{"testMatch":["**/*.test.js"],"testEnvironment":"node"}',
            ],
            {"example.test.js": js_test},
            int(failed),
        )
        case(
            f"vitest_{suffix}",
            [
                node,
                npm / "vitest/vitest.mjs",
                "run",
                "--pool=threads",
                "--maxWorkers=1",
                "--reporter=verbose",
            ],
            {
                "example.test.js": "import { test, expect } from 'vitest';\n" + js_test,
            },
            int(failed),
            ("vitest",),
        )
        case(
            f"go_test_{suffix}",
            [prefix / "go/bin/go", "test", "-v", "./..."],
            {
                "go.mod": "module fixture\n\ngo 1.24\n",
                "example_test.go": 'package fixture\nimport "testing"\n'
                'func TestCorrect(t *testing.T) { if 1+1 != 2 { t.Fatal("bad sum") } }\n'
                f'func TestWrong(t *testing.T) {{ if 1+1 != {target} {{ t.Fatal("wrong sum") }} }}\n',
            },
            int(failed),
        )
        cargo = {"Cargo.toml": '[package]\nname = "fixture"\nversion = "0.1.0"\nedition = "2024"\n'}
        case(
            f"cargo_test_{suffix}",
            [prefix / "rust/bin/cargo", "test", "--offline"],
            {
                **cargo,
                "src/lib.rs": "#[cfg(test)]\nmod tests {\n    #[test]\n"
                "    fn correct() { assert_eq!(1 + 1, 2); }\n    #[test]\n"
                f"    fn wrong() {{ assert_eq!(1 + 1, {target}); }}\n}}\n",
            },
            101 if failed else 0,
        )
        case(
            f"cargo_build_{suffix}",
            [prefix / "rust/bin/cargo", "build", "--offline"],
            {
                **cargo,
                "src/main.rs": 'fn main() { let _value: i32 = "wrong"; }\n'
                if failed
                else "fn main() {}\n",
            },
            101 if failed else 0,
        )
        swift_flags = [
            "--build-system",
            "native",
            "--disable-sandbox",
            "--disable-automatic-resolution",
            "--cache-path",
            str(work / "cache/swift"),
            "--config-path",
            str(work / "config"),
            "--security-path",
            str(work / "security"),
        ]
        case(
            f"swift_build_{suffix}",
            [xcode_bin / "swift", "build", *swift_flags],
            {
                "Package.swift": "// swift-tools-version:6.0\nimport PackageDescription\n"
                'let package = Package(name: "Fixture", targets: [.executableTarget(name: "Fixture")])\n',
                "Sources/Fixture/main.swift": 'let value: Int = "wrong"\n'
                if failed
                else 'print("fixture")\n',
            },
            int(failed),
        )
        for runner in ("xctest", "testing"):
            test = (
                (
                    "import XCTest\n@testable import Fixture\nfinal class ExampleTests: XCTestCase {\n"
                    "  func testCorrect() { XCTAssertEqual(Fixture.add(1, 1), 2) }\n"
                    f"  func testWrong() {{ XCTAssertEqual(Fixture.add(1, 1), {target}) }}\n}}\n"
                )
                if runner == "xctest"
                else (
                    "import Testing\n@testable import Fixture\n"
                    "@Test func correct() { #expect(add(1, 1) == 2) }\n"
                    f"@Test func wrong() {{ #expect(add(1, 1) == {target}) }}\n"
                )
            )
            case(
                f"swift_{runner}_{suffix}",
                [xcode_bin / "swift", "test", *swift_flags],
                {
                    "Package.swift": "// swift-tools-version:6.0\nimport PackageDescription\n"
                    'let package = Package(name: "Fixture", targets: [.target(name: "Fixture"), '
                    '.testTarget(name: "FixtureTests", dependencies: ["Fixture"])])\n',
                    "Sources/Fixture/add.swift": "public func add(_ a: Int, _ b: Int) -> Int { a + b }\n",
                    "Tests/FixtureTests/ExampleTests.swift": test,
                },
                int(failed),
            )
        case(
            f"tsc_{suffix}",
            [node, npm / "typescript/bin/tsc", "--noEmit", "--pretty", "false", "example.ts"],
            {
                "example.ts": "const value: string = 123;\n"
                if failed
                else 'const value: string = "ok";\n',
            },
            int(failed),
        )
        eslint_files = {
            "eslint.config.mjs": 'export default [{languageOptions:{globals:{console:"readonly"}},'
            'rules:{"no-unused-vars":"error","no-undef":"error"}}];\n',
            "example.js": "const unused = 1;\nmissing();\n"
            if failed
            else "const value = 1;\nconsole.log(value);\n",
        }
        for style in ("stylish", "unix"):
            case(
                f"eslint_{style}_{suffix}",
                [node, npm / "eslint/bin/eslint.js", "-f", style, "example.js"],
                eslint_files,
                int(failed),
                ("eslint-formatter-unix",),
            )
        case(
            f"mypy_{suffix}",
            [
                REPO / ".venv/bin/python",
                "-m",
                "mypy",
                "--config-file",
                "mypy.ini",
                "--no-incremental",
                "--show-column-numbers",
                "example.py",
            ],
            {
                "mypy.ini": "[mypy]\n",
                "example.py": 'value: int = "wrong"\n' if failed else "value: int = 1\n",
            },
            int(failed),
        )
        for variant, flags in (("ruff", []), ("ruff_concise", ["--output-format", "concise"])):
            case(
                f"{variant}_{suffix}",
                [REPO / ".venv/bin/ruff", "check", "--isolated", *flags, "example.py"],
                {
                    "example.py": "print(undefined_name)\n" if failed else 'print("fixture")\n',
                },
                int(failed),
            )
        c = (
            "int main(void) { return missing_symbol; }\n"
            if failed
            else "int main(void) { return 0; }\n"
        )
        for compiler in ("clang", "gcc"):
            case(
                f"{compiler}_{suffix}",
                [compiler, "-fsyntax-only", "example.c"],
                {"example.c": c},
                int(failed),
            )
        case(
            f"make_{suffix}",
            ["make"],
            {"example.c": c, "Makefile": "all:\n\tclang -c example.c -o example.o\n"},
            2 if failed else 0,
        )
    case(
        "pytest_two_fail",
        [py, "-m", "pytest", "-q", "--color=no", "-c", "pytest.ini"],
        {
            "pytest.ini": "[pytest]\n",
            "test_example.py": "def test_first():\n    assert 1 == 2\n\ndef test_second():\n    assert 3 == 4\n",
        },
        1,
    )
    case(
        "pytest_setup_error",
        [py, "-m", "pytest", "-q", "--color=no", "-c", "pytest.ini"],
        {
            "pytest.ini": "[pytest]\n",
            "test_example.py": "import pytest\n\n@pytest.fixture\ndef broken():\n"
            "    raise RuntimeError('fixture setup failed')\n\ndef test_use(broken):\n    pass\n",
        },
        1,
    )
    case(
        "pytest_collection_error",
        [py, "-m", "pytest", "-q", "--color=no", "-c", "pytest.ini"],
        {
            "pytest.ini": "[pytest]\n",
            "test_example.py": "import codex_missing_fixture_module\n",
        },
        2,
    )
    print(json.dumps({"fixture_count": len(manifest), "workdir": str(work)}), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("toolchain_root", type=Path)
    parser.add_argument("--only", default="", help="comma-separated capture names")
    args = parser.parse_args()
    capture(args.toolchain_root.resolve(), set(filter(None, args.only.split(","))))
