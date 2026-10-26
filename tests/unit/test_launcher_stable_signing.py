"""Credential trust must not be replaced by a per-build ad-hoc identity."""

import os
import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]


def _sign_frontend(tmp_path, *, identity=True, fail_sign=False, revoked=False, fail_verify=False):
    source = (ROOT / "scripts/run_frontend.sh").read_text()
    resolver = re.search(r"^_resolve_sign_identity\(\) \{\n.*?^\}", source, re.M | re.S)
    assert resolver
    block = source[source.index("# Sign with a stable identity"):
                   source.index('echo "[frontend] App bundle verified')]
    bundle = tmp_path / "fixture.app"
    resources = bundle / "Contents/Resources/AIAgentUI_AIAgentApp.bundle"
    resources.mkdir(parents=True)
    (resources / "secrets.json").write_text("[]")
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
    return subprocess.run(["/bin/bash", "-c", script + resolver.group() + "\n" + block],
                          env=env, text=True, capture_output=True, timeout=5)


@pytest.mark.parametrize("failure", ["missing", "sign", "revoked", "verify"])
def test_frontend_refuses_launch_if_stable_signature_is_unavailable(tmp_path, failure):
    result = _sign_frontend(tmp_path, identity=failure != "missing", fail_sign=failure == "sign",
                            revoked=failure == "revoked", fail_verify=failure == "verify")
    assert result.returncode != 0, "Invalid signing must not reach app launch"
    assert "ADHOC_SELECTED" not in result.stdout + result.stderr


def test_frontend_accepts_verified_stable_identity(tmp_path):
    result = _sign_frontend(tmp_path)
    assert result.returncode == 0, result.stderr
    assert "ADHOC_SELECTED" not in result.stdout + result.stderr


@pytest.mark.parametrize("failure", ["missing", "sign", "binary", "adhoc"])
def test_bootstrap_refuses_unstable_signing(tmp_path, failure):
    source = (ROOT / "scripts/start_latest_app.sh").read_text()
    block = source[source.index('if [[ -e "${SIGN_BINARY}" ]]'):
                   source.index("# Phase 2: Launch backend")]
    binary = tmp_path / "AIAgentApp"
    if failure != "binary":
        binary.touch()
    env = dict(os.environ, SIGN_BINARY=str(binary), AI_AGENT_RUN_DIR=str(tmp_path),
               SIGN_BUNDLE_ID="com.aiagent.AIAgentApp")
    identity = "-" if failure == "adhoc" else "Fixture Dev"
    script = f"""set -euo pipefail
_resolve_sign_identity() {{ printf '%s' '{identity}'; return {1 if failure == "missing" else 0}; }}
codesign() {{ return {1 if failure == "sign" else 0}; }}
"""
    result = subprocess.run(["/bin/bash", "-c", script + block], env=env,
                            text=True, capture_output=True, timeout=5)
    assert result.returncode != 0, "Bootstrap must stop before launching an unstable identity"
