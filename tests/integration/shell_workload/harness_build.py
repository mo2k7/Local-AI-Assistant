"""Builds the headless Swift shell harness from the app's REAL shell sources.

The binary is cached by a hash of every input (sources, extracted declarations, the
compiler version and flags) under the system temp directory, never in the repo or the
owner's home. ``secrets.json`` (the redactor's patterns) is copied next to it, where
``Bundle.main`` finds it for a bare executable.
"""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
UI = REPO / "ui" / "AIAgentUI"
HARNESS_SOURCE = Path(__file__).resolve().parent / "harness" / "ShellWorkloadHarness.swift"
# AgentVMRunner.swift imports the AgentVM package, which only SwiftPM can provide; the
# harness compiles this stand-in instead (no VM: every run takes the host engine).
VM_RUNNER = "AgentVMRunner.swift"
VM_RUNNER_STUB = Path(__file__).resolve().parent / "harness" / "AgentVMRunnerStub.swift"
SECRETS_JSON = UI / "Services" / "Shell" / "Resources" / "secrets.json"

# Whole files compiled as they are.
_FILES = (
    "Services/ComputerUse/Live/ShellApprovalLatch.swift",
    "State/ShellState.swift",
    "State/ShellDisplayBuffer.swift",
    "State/ShellCopyText.swift",
    "IPC/DebugLogger.swift",
)
# Top-level declarations copied verbatim out of files that also hold app-only code.
_EXTRACTS = (
    ("IPC/MessageProtocol.swift", ("let kJSONRPCVersion", "struct IPCRequest",
                                   "struct AnyCodable", "struct SystemResponse")),
    ("Views/Approval/ApprovalCardModel.swift", ("enum ApprovalDisplayText",)),
)
SWIFT_FLAGS = ("-O", "-parse-as-library", "-module-name", "ShellWorkloadHarness")


class HarnessUnavailable(Exception):
    """The platform lacks swiftc or sandbox-exec."""


def _extract(path: Path, heads: tuple[str, ...]) -> str:
    lines = path.read_text(encoding="utf-8").splitlines()
    out: list[str] = ["import Foundation", ""]
    for head in heads:
        start = next((i for i, line in enumerate(lines) if line.startswith(head)), None)
        if start is None:
            raise RuntimeError(f"{path.name}: declaration {head!r} not found")
        if lines[start].rstrip().endswith("{"):
            end = next(i for i in range(start + 1, len(lines)) if lines[i] == "}")
        else:
            end = start
        out.extend(lines[start:end + 1])
        out.append("")
    return "\n".join(out)


def _shell_sources() -> list[Path]:
    return sorted(p for p in (UI / "Services" / "Shell").glob("*.swift") if p.name != VM_RUNNER)


def _tool(name: str) -> str | None:
    found = shutil.which(name)
    return found or (f"/usr/bin/{name}" if Path(f"/usr/bin/{name}").exists() else None)


def build_harness() -> Path:
    """The harness binary (built once per input hash). Raises HarnessUnavailable."""
    swiftc = _tool("swiftc")
    if swiftc is None or _tool("sandbox-exec") is None:
        raise HarnessUnavailable("swiftc or sandbox-exec is not available")
    try:
        version = subprocess.run([swiftc, "--version"], capture_output=True, text=True,
                                 timeout=60, check=True).stdout
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError(f"swiftc --version failed: {exc}") from exc

    extracted = {f"Extracted_{Path(rel).stem}.swift": _extract(UI / rel, heads)
                 for rel, heads in _EXTRACTS}
    inputs = [*_shell_sources(), *(UI / rel for rel in _FILES), HARNESS_SOURCE, VM_RUNNER_STUB,
              SECRETS_JSON]
    digest = hashlib.sha256()
    digest.update(version.encode())
    digest.update(" ".join(SWIFT_FLAGS).encode())
    for path in inputs:
        digest.update(str(path.relative_to(REPO)).encode())
        digest.update(path.read_bytes())
    for name, text in sorted(extracted.items()):
        digest.update(name.encode())
        digest.update(text.encode())
    out_dir = Path(tempfile.gettempdir()) / "ai-agent-shell-workload" / digest.hexdigest()[:20]
    binary = out_dir / "shell-workload-harness"
    if binary.exists() and (out_dir / "secrets.json").exists():
        return binary

    out_dir.mkdir(parents=True, exist_ok=True)
    gen_dir = out_dir / "extracted"
    gen_dir.mkdir(exist_ok=True)
    for name, text in extracted.items():
        (gen_dir / name).write_text(text, encoding="utf-8")
    tmp_binary = out_dir / f".build-{os.getpid()}"
    cmd = [swiftc, *SWIFT_FLAGS, "-o", str(tmp_binary),
           *(str(p) for p in _shell_sources()), *(str(UI / rel) for rel in _FILES),
           *(str(gen_dir / name) for name in sorted(extracted)), str(HARNESS_SOURCE),
           str(VM_RUNNER_STUB)]
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    if proc.returncode != 0:
        errors = "\n".join(line for line in proc.stderr.splitlines() if "error:" in line)
        raise RuntimeError(f"harness build failed:\n{errors[:4000]}")
    shutil.copyfile(SECRETS_JSON, out_dir / "secrets.json")
    os.replace(tmp_binary, binary)
    return binary

