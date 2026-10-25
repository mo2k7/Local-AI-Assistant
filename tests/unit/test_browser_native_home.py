"""Browser launch must retain explicit native-home isolation without secrets."""

import os
import subprocess
import sys
from types import SimpleNamespace

import pytest

from agent_host.adapters.tools.browse_web import render
from agent_host.adapters.tools.files import process


async def capture_launch(tmp_path, monkeypatch):
    import playwright.async_api

    home = tmp_path / "native-home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("CFFIXED_USER_HOME", str(home))
    monkeypatch.setenv("__CFPREFERENCES_AVOID_DAEMON", "1")
    monkeypatch.setenv("GOOGLE_API_KEY", "fixture-secret")
    monkeypatch.setenv("AI_AGENT_MEMORY_MASTER_KEY_B64", "fixture-secret")
    monkeypatch.setenv("DYLD_INSERT_LIBRARIES", "fixture-must-not-propagate")
    captured = {}
    stopped = []

    async def launch(**kwargs):
        captured.update(kwargs)
        raise render.RenderError("fixture launch boundary reached")

    async def start():
        return SimpleNamespace(
            webkit=SimpleNamespace(executable_path=sys.executable, launch=launch)
        )

    async def stop(*_args):
        stopped.append(True)

    async def resolve(_host, _port):
        return ["93.184.216.34"]

    async def must_not_connect(*_args):
        raise AssertionError("No page or external connection is allowed in this probe")

    monkeypatch.setattr(
        playwright.async_api,
        "async_playwright",
        lambda: SimpleNamespace(start=start, __aexit__=stop),
    )
    with pytest.raises(render.RenderError, match="fixture launch boundary reached"):
        await render.render_page("https://public.test/", resolve=resolve, connect=must_not_connect)
    assert stopped == [True]
    return home, captured


@pytest.mark.asyncio
async def test_browser_launch_keeps_native_isolation_and_excludes_secrets(tmp_path, monkeypatch):
    home, captured = await capture_launch(tmp_path, monkeypatch)
    environment = captured["env"]
    assert environment["CFFIXED_USER_HOME"] == str(home)
    assert environment["__CFPREFERENCES_AVOID_DAEMON"] == "1"
    assert "GOOGLE_API_KEY" not in environment
    assert "DYLD_INSERT_LIBRARIES" not in environment
    assert not any(key.startswith("AI_AGENT_") for key in environment)
    assert captured["headless"] is True


@pytest.mark.asyncio
async def test_browser_environment_resolves_the_actual_native_temporary_home(tmp_path, monkeypatch):
    home, captured = await capture_launch(tmp_path, monkeypatch)
    # Use the exact filtered browser environment with real Foundation. Even the
    # failing probe cannot access the owner's home or native preference services.
    profile = process._NO_NETWORK_PROFILE + (
        '(deny mach-lookup (global-name "com.apple.cfprefsd.agent"))'
        '(deny mach-lookup (global-name "com.apple.cfprefsd.daemon"))'
    )
    result = subprocess.run(
        [
            "/usr/bin/sandbox-exec",
            "-p",
            profile,
            sys.executable,
            "-B",
            "-c",
            "import Foundation; print(Foundation.NSHomeDirectory())",
        ],
        env=captured["env"],
        capture_output=True,
        text=True,
        timeout=10,
    )
    assert result.returncode == 0, result.stderr
    actual_home = result.stdout.strip()
    # Foundation may spell the macOS /private/var alias as /var. Restrict the
    # comparison to these exact temporary paths before inspecting either inode.
    aliases = {str(home), str(home).replace("/private/var/", "/var/", 1)}
    assert actual_home in aliases
    assert os.path.samefile(actual_home, home)
