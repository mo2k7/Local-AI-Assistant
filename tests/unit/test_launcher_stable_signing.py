"""Credential trust must not be replaced by a per-build ad-hoc identity."""

import os
import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]


def _function(name: str) -> str:
    source = (ROOT / "scripts/start_latest_app.sh").read_text()
    match = re.search(r"^" + re.escape(name) + r"\(\) \{\n.*?^\}", source, re.M | re.S)
    assert match is not None, name
    return match.group()


def _app_resources(bundle: Path, *, math_fonts: bool = True, math_license: bool = True) -> None:
    """The resources the verify step checks: the app's own bundle, SwiftMath's fonts and notice."""
    resources = bundle / "Contents/Resources/AIAgentUI_AIAgentApp.bundle"
    resources.mkdir(parents=True)
    (resources / "secrets.json").write_text("[]")
    if math_fonts:
        fonts = bundle / "Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle"
        fonts.mkdir(parents=True)
        (fonts / "latinmodern-math.otf").write_bytes(b"OTTO")
    if math_license:
        notice = bundle / "Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources"
        notice.mkdir(parents=True, exist_ok=True)
        (notice / "SwiftMath-LICENSE.txt").write_text("MIT License")


def _sign_frontend(tmp_path, *, identity=True, fail_sign=False, revoked=False, fail_verify=False,
                   math_fonts=True, math_license=True):
    resolver = _function("_resolve_sign_identity")
    block = _function("_sign_and_verify_bundle") + "\n_sign_and_verify_bundle\n"
    bundle = tmp_path / "fixture.app"
    _app_resources(bundle, math_fonts=math_fonts, math_license=math_license)
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("AI_AGENT_") and key not in {"BASH_ENV", "ENV"}}
    env.update(APP_BUNDLE=str(bundle), LOG_FILE=str(tmp_path / "sign.log"),
               SIGN_BUNDLE_ID="com.aiagent.AIAgentApp", PRODUCTS_DIR=str(tmp_path))
    script = f'''set -euo pipefail
security() {{ {'printf \'1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Fixture Dev"\\n\'' if identity else ':'}; }}
codesign() {{
  if [[ "$1" == --verify ]]; then return {1 if fail_verify else 0}; fi
  if [[ "$*" == *'--sign -'* ]]; then printf 'ADHOC_SELECTED\\n'; fi
  return {1 if fail_sign else 0}
}}
spctl() {{ {'printf CERT_REVOKED; return 1' if revoked else 'return 0'}; }}
'''
    return subprocess.run(["/bin/bash", "-c", script + resolver + "\n" + block],
                          env=env, text=True, capture_output=True, timeout=5)


@pytest.mark.parametrize("failure", ["missing", "sign", "revoked", "verify"])
def test_frontend_refuses_launch_if_stable_signature_is_unavailable(tmp_path, failure):
    result = _sign_frontend(tmp_path, identity=failure != "missing", fail_sign=failure == "sign",
                            revoked=failure == "revoked", fail_verify=failure == "verify")
    assert result.returncode != 0, "Invalid signing must not reach app launch"
    assert "ADHOC_SELECTED" not in result.stdout + result.stderr


def test_frontend_refuses_an_app_without_swiftmath_fonts(tmp_path):
    result = _sign_frontend(tmp_path, math_fonts=False)
    assert result.returncode == 1
    assert "SwiftMath_SwiftMath.bundle has no latinmodern-math.otf" in result.stderr
    assert "chat math would trap on its first formula" in result.stderr


def test_frontend_refuses_an_app_without_swiftmaths_license_notice(tmp_path):
    result = _sign_frontend(tmp_path, math_license=False)
    assert result.returncode == 1
    assert "SwiftMath_SwiftMath.bundle has no SwiftMath-LICENSE.txt" in result.stderr
    assert "SwiftMath's MIT notice must ship with it" in result.stderr


def test_frontend_accepts_verified_stable_identity(tmp_path):
    result = _sign_frontend(tmp_path)
    assert result.returncode == 0, result.stderr
    assert "ADHOC_SELECTED" not in result.stdout + result.stderr


@pytest.mark.parametrize("failure", ["missing", "adhoc"])
def test_bootstrap_refuses_unstable_signing_before_building(failure):
    """The launcher stops before the long build when no stable identity exists."""
    identity = "-" if failure == "adhoc" else "Fixture Dev"
    script = f"""set -euo pipefail
_resolve_sign_identity() {{ printf '%s' '{identity}'; return {1 if failure == "missing" else 0}; }}
""" + _function("_require_stable_identity") + "\n_require_stable_identity\necho REACHED_BUILD\n"
    result = subprocess.run(["/bin/bash", "-c", script], text=True, capture_output=True, timeout=5)
    assert result.returncode != 0, "Bootstrap must stop before building with an unstable identity"
    assert "REACHED_BUILD" not in result.stdout


def test_bootstrap_accepts_a_stable_identity():
    script = """set -euo pipefail
_resolve_sign_identity() { printf '%s' 'Fixture Dev'; }
""" + _function("_require_stable_identity") + "\n_require_stable_identity\necho REACHED_BUILD\n"
    result = subprocess.run(["/bin/bash", "-c", script], text=True, capture_output=True, timeout=5)
    assert result.returncode == 0 and "REACHED_BUILD" in result.stdout


@pytest.mark.parametrize("output", ["", "error: something broke"])
def test_a_failed_swift_build_is_never_reported_as_success(tmp_path, output):
    """The build's own exit status decides, whatever the filtered output shows."""
    script = f"""set -euo pipefail
PROJECT_ROOT={str(tmp_path)!r}; CACHE_ROOT={str(tmp_path / "cache")!r}
AI_AGENT_SWIFT_BUILD_DIR={str(tmp_path / "build")!r}; BUILD_LOG={str(tmp_path / "build.log")!r}
swift() {{ printf '%s\\n' {output!r}; return 3; }}
""" + _function("_swift_build_once") + "\nif _swift_build_once; then echo GREEN; else echo RED=$?; fi\n"
    result = subprocess.run(["/bin/bash", "-c", script], text=True, capture_output=True, timeout=5)
    assert "RED=3" in result.stdout, result.stdout + result.stderr


def test_the_helper_is_signed_before_the_app_that_seals_it(tmp_path):
    """Phase G: the Full Access helper (nested code) gets the same stable identity, its own
    identifier and the hardened runtime, and is signed before the app."""
    resolver = _function("_resolve_sign_identity")
    block = _function("_sign_and_verify_bundle") + "\n_sign_and_verify_bundle\n"
    bundle = tmp_path / "fixture.app"
    _app_resources(bundle)
    (bundle / "Contents/MacOS").mkdir(parents=True)
    (bundle / "Contents/MacOS/AIAgentHelper").write_text("")
    calls = tmp_path / "calls.log"
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("AI_AGENT_") and key not in {"BASH_ENV", "ENV"}}
    env.update(APP_BUNDLE=str(bundle), LOG_FILE=str(tmp_path / "sign.log"),
               SIGN_BUNDLE_ID="com.aiagent.AIAgentApp", PRODUCTS_DIR=str(tmp_path), CALLS=str(calls))
    script = '''set -euo pipefail
security() { printf '1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Fixture Dev"\\n'; }
codesign() { printf '%s\\n' "$*" >> "$CALLS"; return 0; }
spctl() { return 0; }
'''
    result = subprocess.run(["/bin/bash", "-c", script + resolver + "\n" + block],
                            env=env, text=True, capture_output=True, timeout=5)
    assert result.returncode == 0, result.stderr
    lines = calls.read_text().splitlines()
    helper = next(i for i, line in enumerate(lines) if line.endswith("Contents/MacOS/AIAgentHelper"))
    app = next(i for i, line in enumerate(lines) if "--identifier com.aiagent.AIAgentApp" in line)
    assert helper < app
    assert "--identifier com.aiagent.helper --options runtime --sign Fixture Dev" in lines[helper]
    assert "--sign -" not in calls.read_text()


def test_the_bundle_carries_the_helper_and_its_daemon_plist():
    source = (ROOT / "scripts/start_latest_app.sh").read_text()
    assemble = _function("_assemble_bundle")
    assert 'Contents/MacOS/AIAgentHelper' in assemble
    assert "Contents/Library/LaunchDaemons/com.aiagent.helper.plist" in assemble
    assert "--product AIAgentHelper" in source
    import plistlib

    plist = plistlib.loads((ROOT / "ui/AIAgentUI/App/LaunchDaemons/com.aiagent.helper.plist").read_bytes())
    assert plist["Label"] == "com.aiagent.helper"
    assert plist["BundleProgram"] == "Contents/MacOS/AIAgentHelper"
    assert plist["MachServices"] == {"com.aiagent.helper.xpc": True}
    assert plist["AssociatedBundleIdentifiers"] == ["com.aiagent.AIAgentApp"]


def test_the_hidden_macs_guest_agent_is_signed_before_the_app(tmp_path):
    """Phase H: agentd-mac (nested code the app copies into the hidden Mac's setup) gets the
    same stable identity, its own identifier and the hardened runtime, before the app."""
    resolver = _function("_resolve_sign_identity")
    block = _function("_sign_and_verify_bundle") + "\n_sign_and_verify_bundle\n"
    bundle = tmp_path / "fixture.app"
    _app_resources(bundle)
    (bundle / "Contents/Helpers").mkdir(parents=True)
    (bundle / "Contents/Helpers/agentd-mac").write_text("")
    calls = tmp_path / "calls.log"
    env = {key: value for key, value in os.environ.items()
           if not key.startswith("AI_AGENT_") and key not in {"BASH_ENV", "ENV"}}
    env.update(APP_BUNDLE=str(bundle), LOG_FILE=str(tmp_path / "sign.log"),
               SIGN_BUNDLE_ID="com.aiagent.AIAgentApp", PRODUCTS_DIR=str(tmp_path), CALLS=str(calls))
    script = '''set -euo pipefail
security() { printf '1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Fixture Dev"\\n'; }
codesign() { printf '%s\\n' "$*" >> "$CALLS"; return 0; }
spctl() { return 0; }
'''
    result = subprocess.run(["/bin/bash", "-c", script + resolver + "\n" + block],
                            env=env, text=True, capture_output=True, timeout=5)
    assert result.returncode == 0, result.stderr
    lines = calls.read_text().splitlines()
    agent = next(i for i, line in enumerate(lines) if line.endswith("Contents/Helpers/agentd-mac"))
    app = next(i for i, line in enumerate(lines) if "--identifier com.aiagent.AIAgentApp" in line)
    assert agent < app
    assert "--identifier com.aiagent.agentd-mac --options runtime --sign Fixture Dev" in lines[agent]


def test_the_bundle_carries_the_hidden_macs_guest_agent():
    source = (ROOT / "scripts/start_latest_app.sh").read_text()
    assemble = _function("_assemble_bundle")
    assert 'Contents/Helpers/agentd-mac' in assemble
    assert "--package-path runtime/AgentVM -c release --product agentd-mac" in source
