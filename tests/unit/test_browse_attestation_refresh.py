"""Attestation renewal must target the active data file and follow passing tests."""
import json
import subprocess

import pytest

from scripts import update_browse_security_attestation as refresh


@pytest.mark.parametrize('passing', [False, True])
def test_attestation_is_updated_only_after_passing_suite(tmp_path, monkeypatch, passing):
    active = tmp_path / 'agent_host/adapters/tools/browse_web/data/browse_security_attestation.json'
    legacy = tmp_path / 'agent_host/tools/data/browse_security_attestation.json'
    for path in (active, legacy):
        path.parent.mkdir(parents=True)
        path.write_text('{"status": "old"}')
    monkeypatch.setattr(refresh, '__file__', str(tmp_path / 'scripts/update_browse_security_attestation.py'))

    def run(*args, **kwargs):
        if not passing:
            raise subprocess.CalledProcessError(1, args[0])
        return subprocess.CompletedProcess(args[0], 0)

    monkeypatch.setattr(subprocess, 'run', run)
    if passing:
        refresh.main()
        assert json.loads(active.read_text())['status'] == 'pass'
    else:
        with pytest.raises(subprocess.CalledProcessError):
            refresh.main()
        assert json.loads(active.read_text())['status'] == 'old'
    assert json.loads(legacy.read_text())['status'] == 'old'
