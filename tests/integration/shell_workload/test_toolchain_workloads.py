"""Native toolchains build and run inside the real shell sandbox, without an app."""

from __future__ import annotations

import json

import pytest

from tests.integration.shell_workload.workload import run_one

pytestmark = pytest.mark.e2e_shell


def test_explicit_native_swift_package_and_foundation_atomic_write(world) -> None:
    project = world.fresh_dir("swift-toolchain")
    (project / "Sources").mkdir()
    (project / "Package.swift").write_text(
        '// swift-tools-version:6.0\nimport PackageDescription\n'
        'let package = Package(name: "NativeFixture", targets: ['
        '.executableTarget(name: "NativeFixture", path: "Sources")])\n'
    )
    (project / "Sources/main.swift").write_text(
        'import Foundation\n'
        'let env = ProcessInfo.processInfo.environment\n'
        'let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()\n'
        'let expectedHome = URL(fileURLWithPath: env["HOME"]!).resolvingSymlinksInPath()\n'
        'guard home == expectedHome else { print("native home mismatch:", home, expectedHome); exit(3) }\n'
        'let native = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()\n'
        'let shell = URL(fileURLWithPath: env["TMPDIR"]!).resolvingSymlinksInPath()\n'
        'guard native == shell else { print("native temp mismatch:", native, shell); exit(4) }\n'
        'try Data("atomic fixture\\n".utf8).write(to: URL(fileURLWithPath: "artifact.txt"), '
        'options: .atomic)\n'
        'print("native paths and atomic write verified")\n'
    )
    chat = world.app.new_chat()
    run_one(world.app, chat, f"cd {project}")
    built = run_one(
        world.app, chat,
        'SWIFTPM_MODULECACHE_OVERRIDE="$PWD/modules" CLANG_MODULE_CACHE_PATH="$PWD/modules" '
        "swift build --build-system native --disable-sandbox --disable-automatic-resolution "
        "--scratch-path build --cache-path cache --config-path config --security-path security",
        owner=[("once", False)], timeout=180,
    )
    assert built.response["exit_code"] == 0, json.dumps(built.response, indent=2)
    assert built.response["timed_out"] is False
    assert built.runs[-1]["allow_network"] is False
    assert "sandbox_apply" not in built.response["output"]
    assert "xcrun: error:" not in built.response["output"]
    ran = run_one(world.app, chat, "build/debug/NativeFixture", owner=[("once", False)])
    assert ran.response["exit_code"] == 0, json.dumps(ran.response, indent=2)
    assert ran.response["output"] == "native paths and atomic write verified\n"
    assert (project / "artifact.txt").read_text() == "atomic fixture\n"
    assert ran.runs[-1]["allow_network"] is False
    # The direct compiler must also keep working when PATH bypasses xcrun's shim.
    compiled = run_one(world.app, chat,
                       "swiftc -module-cache-path modules Sources/main.swift -o direct-fixture",
                       owner=[("once", False)], timeout=180)
    assert compiled.response["exit_code"] == 0, json.dumps(compiled.response, indent=2)
    direct = run_one(world.app, chat, "./direct-fixture", owner=[("once", False)])
    assert direct.response["exit_code"] == 0, json.dumps(direct.response, indent=2)
    assert direct.response["output"] == "native paths and atomic write verified\n"
    world.record("toolchain", "swift_native_build_ms", built.response["duration_ms"])
