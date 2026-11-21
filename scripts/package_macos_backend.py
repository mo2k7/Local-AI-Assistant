#!/usr/bin/env python3.13
"""Stage trusted backend assets and provision the dependencies for a local Xcode install.

Run with --bundle <staged .app> before code signing, or --runtime-only. The checkout,
Poetry, and Git are build inputs. The resulting app uses only its signed resources
and its versioned runtime in this user's Application Support on this Mac.
"""

import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


REPO = Path(__file__).resolve().parents[1]
EXTRA_FILES = (
    "agent_host/adapters/tools/browse_web/data/anti_bot_signatures.json",
    "agent_host/adapters/tools/browse_web/data/browse_compliance_policy.json",
    "agent_host/adapters/tools/browse_web/data/browse_security_attestation.json",
    "agent_host/adapters/tools/browse_web/webkit_globals.json",
    "knowledge-vault/plans/system-prompt-v1.md",
    "tests/fixtures/shell/secrets.json",
    "scripts/ensure-backend-tls.sh",
    "poetry.lock",
    "pyproject.toml",
)


def runtime_id() -> str:
    return hashlib.sha256((REPO / "poetry.lock").read_bytes()).hexdigest()


def provision_runtime(digest: str) -> Path:
    parent = Path.home() / "Library/Application Support/AIAgent/InstalledRuntimes"
    runtime = parent / digest
    for directory in (parent, runtime):
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        if directory.is_symlink() or directory.stat().st_uid != os.getuid():
            raise ValueError(f"Expected a private runtime directory at {directory}")
        directory.chmod(0o700)

    venv = runtime / ".venv"
    python = venv / "bin/python"
    with (runtime / "install.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if venv.is_symlink():
            raise ValueError(f"Expected a local environment at {venv}")
        if not python.is_file():
            # Create at the final path. Console scripts in a virtualenv record absolute paths.
            subprocess.run([sys.executable, "-I", "-m", "venv", str(venv)], check=True)
        version = subprocess.check_output(
            [python, "-I", "-c", "import sys; print(sys.version_info[:2])"], text=True
        ).strip()
        if version != "(3, 13)":
            raise ValueError(f"Expected Python 3.13 at {python}, found {version}")
        env = dict(os.environ)
        for key in ("PYTHONPATH", "PYTHONHOME", "CONDA_PREFIX", "CONDA_DEFAULT_ENV", "POETRY_ACTIVE"):
            env.pop(key, None)
        env.update(VIRTUAL_ENV=str(venv), PATH=f"{venv}/bin:{env['PATH']}", PYTHONNOUSERSITE="1")
        selected = subprocess.check_output(
            ["poetry", "env", "info", "--path"], cwd=REPO, env=env, text=True
        ).strip()
        if not selected or not Path(selected).samefile(venv):
            raise RuntimeError("Poetry did not select the dedicated application runtime")
        subprocess.run(
            ["poetry", "install", "--only", "main", "--no-root", "--no-ansi", "--no-interaction"],
            cwd=REPO, env=env, check=True,
        )
        subprocess.run([python, "-I", "-m", "pip", "check"], check=True)
        env.update(PLAYWRIGHT_BROWSERS_PATH=str(runtime / "browsers"), PLAYWRIGHT_SKIP_BROWSER_GC="1")
        subprocess.run([python, "-I", "-m", "playwright", "install", "webkit"], env=env, check=True)
    return python


def copy_payload(dest: Path, digest: str) -> None:
    files = subprocess.check_output(
        ["git", "ls-files", "-z", "--", "agent_host", "schemas", *EXTRA_FILES], cwd=REPO,
    ).split(b"\0")
    entries = {Path(os.fsdecode(name)) for name in files if name}
    if any(Path(name) not in entries for name in (*EXTRA_FILES, "agent_host/main.py", "schemas/files.json")):
        raise ValueError("The checkout is missing required tracked backend assets")
    for relative in sorted(entries):
        source_module = relative.parts[0] == "agent_host" and relative.suffix == ".py"
        schema = relative.parts[0] == "schemas" and relative.suffix == ".json"
        if not (source_module or schema or relative.as_posix() in EXTRA_FILES):
            continue
        source = REPO / relative
        if source.resolve(strict=True) != source or not source.is_file():
            raise ValueError(f"Expected a regular tracked file at {source}")
        target = dest / relative
        target.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(source, target)
        target.chmod(0o755 if relative.as_posix() == "scripts/ensure-backend-tls.sh" else 0o644)
    (dest / "runtime-id").write_text(digest + "\n", encoding="ascii")


def verify_payload(dest: Path, python: Path) -> None:
    # Import modules only. This path never calls the backend entry point, opens a socket,
    # reads credentials or asks the browser driver to launch.
    check = """
from pathlib import Path
from agent_host import main
from agent_host.adapters.tools.shell.redact import redact
from agent_host.config import _get_project_root
from agent_host.schema_validator import SchemaValidator
from agent_host.system_prompt import load_system_prompt
import Vision, Quartz, docx, openpyxl, pptx, pypdf
assert _get_project_root().resolve() == Path.cwd()
assert SchemaValidator(Path("schemas")).schemas and load_system_prompt()
assert redact("hello") == "hello"
"""
    subprocess.run([python, "-E", "-s", "-B", "-c", check], cwd=dest, check=True)


def assemble_bundle(bundle: Path, digest: str, python: Path) -> None:
    resources = bundle / "Contents/Resources"
    if bundle.suffix != ".app" or resources.resolve(strict=True) != resources or not resources.is_dir():
        raise ValueError("Expected a staged .app containing a regular Contents/Resources folder")
    dest = resources / "Backend"
    if dest.is_symlink() or (dest.exists() and not (dest / "runtime-id").is_file()):
        raise ValueError(f"Refusing to replace an unmanaged asset at {dest}")
    with tempfile.TemporaryDirectory(prefix=".backend-stage-", dir=resources) as temporary:
        staging = Path(temporary)
        payload = staging / "Backend"
        payload.mkdir()
        copy_payload(payload, digest)
        verify_payload(payload, python)
        previous = staging / "previous"
        if dest.exists():
            dest.rename(previous)
        try:
            payload.rename(dest)
        except OSError:
            if previous.exists():
                previous.rename(dest)
            raise
    print(f"Staged {dest}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--runtime-only", action="store_true")
    action.add_argument("--bundle", type=Path, help="Xcode .app to stage before final signing")
    args = parser.parse_args()
    if sys.version_info[:2] != (3, 13):
        parser.error("Run this installer with Python 3.13")
    digest = runtime_id()
    python = provision_runtime(digest)
    if args.bundle:
        assemble_bundle(args.bundle.resolve(strict=True), digest, python)
    print(f"Verified local runtime {python.parent.parent}")


if __name__ == "__main__":
    main()
