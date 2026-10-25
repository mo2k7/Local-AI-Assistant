"""Tiny, dependency-free local packages for genuinely offline pip workloads."""

from __future__ import annotations

import io
import tarfile
import textwrap
import zipfile
from pathlib import Path


def wheel_bytes(name: str, message: str) -> bytes:
    buffer = io.BytesIO()
    info = f"{name}-1.0.dist-info"
    files = {
        f"{name}.py": f"def main():\n    print({message!r})\n",
        f"{info}/METADATA": f"Metadata-Version: 2.1\nName: {name}\nVersion: 1.0\n",
        f"{info}/WHEEL": "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
        f"{info}/entry_points.txt": f"[console_scripts]\n{name} = {name}:main\n",
    }
    files[f"{info}/RECORD"] = "".join(f"{path},,\n" for path in [*files, f"{info}/RECORD"])
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for path, contents in files.items():
            archive.writestr(path, contents)
    return buffer.getvalue()


def make_local_packages(directory: Path, *, prefix: str = "codex") -> Path:
    """A wheel plus an sdist: pip reuses built wheels, not arbitrary --find-links wheels.

    The sdist's PEP517 backend needs only stdlib and zero build dependencies. Its wheel
    cache hit proves persistence; the companion wheel proves plain offline installation.
    """
    wheel_name, cache_name = f"{prefix}_wheel_probe", f"{prefix}_cache_probe"
    wheelhouse = directory / "wheelhouse"
    wheelhouse.mkdir(parents=True)
    wheelhouse.joinpath(f"{wheel_name}-1.0-py3-none-any.whl").write_bytes(
        wheel_bytes(wheel_name, "offline wheel CLI works"))
    payload = wheel_bytes(cache_name, "cached wheel CLI works")
    backend = textwrap.dedent(f"""\
        from pathlib import Path

        def build_wheel(wheel_directory, config_settings=None, metadata_directory=None):
            print("BUILDING_LOCAL_CACHE_PROBE")
            name = "{cache_name}-1.0-py3-none-any.whl"
            Path(wheel_directory, name).write_bytes({payload!r})
            return name

        def get_requires_for_build_wheel(config_settings=None):
            return []
        """)
    sources = {
        "pyproject.toml": '[build-system]\nrequires = []\nbuild-backend = "backend"\n'
                          'backend-path = ["."]\n',
        "backend.py": backend,
        "PKG-INFO": f"Metadata-Version: 2.1\nName: {cache_name.replace('_', '-')}\nVersion: 1.0\n",
    }
    with tarfile.open(wheelhouse / f"{cache_name}-1.0.tar.gz", "w:gz") as archive:
        for name, text in sources.items():
            data = text.encode()
            member = tarfile.TarInfo(f"{cache_name}-1.0/{name}")
            member.size = len(data)
            member.mode = 0o644
            archive.addfile(member, io.BytesIO(data))
    return wheelhouse
