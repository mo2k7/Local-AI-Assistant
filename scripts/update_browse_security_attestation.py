#!/usr/bin/env python3
"""Update browse security attestation timestamp after regression tests pass."""

from __future__ import annotations

import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path


def main() -> None:
    root = Path(__file__).resolve().parents[1]
    # Never mark the current code as tested unless the regression suite passes.
    subprocess.run(
        [sys.executable, "scripts/refresh_anti_bot_signatures.py", "--validate"],
        cwd=root, check=True,
    )
    suites = [
        "tests/unit/test_browse_web_security.py",
        "tests/unit/test_browse_web_compliance.py",
        "tests/unit/test_tool_executor_hardening_precision.py",
    ]
    subprocess.run([sys.executable, "-m", "pytest", *suites, "--no-cov", "-q"],
                   cwd=root, check=True)
    path = (
        root
        / "agent_host"
        / "adapters"
        / "tools"
        / "browse_web"
        / "data"
        / "browse_security_attestation.json"
    )
    payload = {}
    if path.exists():
        payload = json.loads(path.read_text(encoding="utf-8"))
    payload["last_security_tested_at"] = datetime.now(timezone.utc).isoformat()
    payload["status"] = "pass"
    payload["suite"] = " + ".join(suites)
    payload["recorded_by"] = "local-security-regression"
    payload["schedule"] = "weekly"
    path.write_text(json.dumps(payload, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Updated attestation: {path}")


if __name__ == "__main__":
    main()
