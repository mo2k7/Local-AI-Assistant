"""Copy installed WebKit program code to a disposable test-only runtime."""
from pathlib import Path
import shutil


def copy_webkit_program(executable: Path, target: Path) -> Path:
    source = executable.parent.resolve(strict=True)
    names = [path for path in source.iterdir() if (
        path.name in {'pw_run.sh', 'protocol.json', 'Playwright.app'}
        or path.name.endswith(('.framework', '.xpc', '.dylib'))
    )]
    for entry in names:
        if entry.is_symlink() and not entry.resolve().is_relative_to(source):
            raise ValueError('WebKit program link points outside its distribution')
        paths = [entry, *entry.rglob('*')] if entry.is_dir() else [entry]
        for path in paths:
            if path.is_symlink() and not path.resolve().is_relative_to(source):
                raise ValueError('WebKit program link points outside its distribution')
    target.mkdir(parents=True, exist_ok=False)
    for entry in names:
        destination = target / entry.name
        if entry.is_dir() and not entry.is_symlink():
            shutil.copytree(entry, destination, symlinks=True)
        else:
            shutil.copy2(entry, destination, follow_symlinks=False)
    return target / executable.name
