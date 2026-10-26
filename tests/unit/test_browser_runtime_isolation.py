"""Only packaged program files move out of the denied owner cache."""
import pytest

from tests.browser_runtime import copy_webkit_program


def test_copy_contains_program_only_and_retains_internal_links(tmp_path):
    source = tmp_path / 'cache' / 'webkit-1'
    (source / 'Playwright.app').mkdir(parents=True)
    (source / 'Playwright.app' / 'binary').write_text('program')
    (source / 'Playwright.app' / 'current').symlink_to('binary')
    (source / 'pw_run.sh').write_text('program launcher')
    (source / 'private-profile.txt').write_text('must not copy')
    copied = copy_webkit_program(source / 'pw_run.sh', tmp_path / 'runtime')
    assert copied.read_text() == 'program launcher'
    assert (copied.parent / 'Playwright.app' / 'current').read_text() == 'program'
    assert not (copied.parent / 'private-profile.txt').exists()


def test_copy_refuses_program_symlink_escaping_distribution(tmp_path):
    source = tmp_path / 'webkit-1'
    (source / 'Playwright.app').mkdir(parents=True)
    (source / 'pw_run.sh').write_text('launcher')
    (source / 'Playwright.app' / 'external').symlink_to(tmp_path / 'owner-data')
    with pytest.raises(ValueError, match='outside'):
        copy_webkit_program(source / 'pw_run.sh', tmp_path / 'runtime')


def test_copied_browser_launcher_profile_still_denies_real_owner_home(tmp_path):
    import os
    import subprocess
    import sys
    from agent_host.adapters.tools.browse_web import render
    launcher = render._sandbox_launcher(tmp_path, sys.executable, 31234)
    result = subprocess.run(
        [str(launcher), '-B', '-c', '''import os,pwd
try:
    os.listdir(pwd.getpwuid(os.getuid()).pw_dir)
except PermissionError:
    print("blocked")
else:
    print("escaped")
'''],
        env={key: value for key, value in os.environ.items() if key in {
            'PATH', 'HOME', 'CFFIXED_USER_HOME', '__CFPREFERENCES_AVOID_DAEMON',
        }}, capture_output=True, text=True, timeout=10,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == 'blocked'
