"""The headless harness must bind native frameworks to its explicit test home."""

import os
import shlex
import sys

import pytest

from agent_host.adapters.tools.files import process
from tests.integration.shell_workload.workload import HarnessApp, Owner


def test_harness_binds_foundation_to_its_explicit_home(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    worker = tmp_path / "worker.py"
    worker.write_text("""import Foundation
import json
import os
import sys
print(json.dumps({"ev": "native-home", "home": str(Foundation.NSHomeDirectory()),
                  "preferences": os.environ.get("__CFPREFERENCES_AVOID_DAEMON")}), flush=True)
for line in sys.stdin:
    if json.loads(line).get("op") == "quit":
        break
""")
    # Even RED cannot touch owner-home files or preference/security services.
    profile = process._NO_NETWORK_PROFILE + (
        '(deny mach-lookup (global-name "com.apple.cfprefsd.agent"))'
        '(deny mach-lookup (global-name "com.apple.cfprefsd.daemon"))'
    )
    launcher = tmp_path / "native-worker"
    launcher.write_text(
        "#!/bin/sh\nexec /usr/bin/sandbox-exec -p "
        + shlex.quote(profile)
        + " "
        + shlex.quote(sys.executable)
        + " -B "
        + shlex.quote(str(worker))
        + ' "$@"\n'
    )
    launcher.chmod(0o700)
    environment = {"HOME": str(home), "PATH": "/usr/bin:/bin"}
    original = environment.copy()
    app = HarnessApp(
        launcher,
        port=1,
        token="fixture-token",
        env=environment,
        owner=Owner(),
        log_path=tmp_path / "stderr.log",
    )
    try:
        event = app.wait(lambda event: event.get("ev") == "native-home", timeout=10)
        aliases = {str(home), str(home).replace("/private/var/", "/var/", 1)}
        assert event["home"] in aliases
        assert os.path.samefile(event["home"], home)
        assert event["preferences"] == "1"
        assert environment == original, "The caller's environment must not be mutated"
    finally:
        app.close(timeout=5)


@pytest.mark.parametrize("home", [None, "", "relative-home"])
def test_harness_refuses_an_implicit_or_relative_home_before_spawning(tmp_path, monkeypatch, home):
    from tests.integration.shell_workload import workload

    def must_not_spawn(*_args, **_kwargs):
        raise AssertionError("Unsafe native HOME reached the process launcher")

    monkeypatch.setattr(workload.subprocess, "Popen", must_not_spawn)
    environment = {} if home is None else {"HOME": home}
    log = tmp_path / "stderr.log"
    with pytest.raises(ValueError, match="explicit.*HOME"):
        HarnessApp(
            tmp_path / "unused",
            port=1,
            token="fixture-token",
            env=environment,
            owner=Owner(),
            log_path=log,
        )
    assert not log.exists()
