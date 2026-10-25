import os
import re
import signal
import subprocess
from pathlib import Path
root = Path.cwd()
evidence = root / "docs/superpowers/plans/2026-10-22-computer-flow/evidence"
env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(root / ".build/cu-module-cache"), AIAGENT_UI_AX_TESTS="0")
base = ["swift", "test", "--package-path", "ui", "--scratch-path", str(root / ".build/cu-handoff-swift"), "--cache-path", str(root / ".build/cu-swift-cache"), "--config-path", str(root / ".build/cu-swift-config"), "--security-path", str(root / ".build/cu-swift-security"), "--disable-sandbox", "--skip-update", "--no-parallel"]
groups = [
    ["FeedbackFlowTests", "AgentPointerMotionTests"],
    ["ComputerUseAgentRoutingTests"],
    ["ComputerUseAgentGateTests"],
    ["ComputerUseAgentRuling110Tests"],
    ["ComputerUseAgentRound2Tests"],
    ["ComputerUseAgentRuling96Tests"],
    ["LiveSessionGlueTests", "LiveOverlayModelTests"],
    ["DocumentActionTests", "NativeNavigationProvenanceTests", "ControlBarPlacementTests", "GuardCardGeometryTests"],
]
failed = []
for i, group in enumerate(groups):
    names = []
    for stem in group:
        source = (root / "ui/Tests/AIAgentUITests/ComputerUseTests" / (stem + ".swift")).read_text()
        names += re.findall(r"@Test\b.*?\bfunc\s+(\w+)\s*\(", source, re.S)
    if not names:
        raise ValueError(group)
    cmd = base + ([] if i == 0 else ["--skip-build"]) + ["--filter", "|".join(names)]
    log = evidence / ("native-suite-%d.log" % i)
    with log.open("w") as out:
        process = subprocess.Popen(cmd, env=env, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=180 if i == 0 else 45)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait()
            code = 124
            out.write("\nBATCH TIMEOUT\n")
    content = log.read_text()
    lines = [line for line in content.splitlines() if "Test run with" in line or "recorded an issue" in line or "error:" in line]
    print(f"Group {i} selectors={len(names)} exit={code} " + " | ".join(lines[-10:]), flush=True)
    if code or "Test run with 0 tests passed" in content:
        failed.append(i)
print("Failed groups:", failed, flush=True)
raise SystemExit(bool(failed))
