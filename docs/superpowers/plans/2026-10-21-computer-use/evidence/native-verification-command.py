import os
import re
import signal
import subprocess
from pathlib import Path
root=Path.cwd()
env=dict(os.environ,CLANG_MODULE_CACHE_PATH=str(root/'.build/cu-module-cache'),AIAGENT_UI_AX_TESTS='0')
base=['swift','test','--package-path','ui','--scratch-path',str(root/'.build/cu-handoff-swift'),'--cache-path',str(root/'.build/cu-swift-cache'),'--config-path',str(root/'.build/cu-swift-config'),'--security-path',str(root/'.build/cu-swift-security'),'--disable-sandbox','--skip-update','--no-parallel']
dir=root/'ui/Tests/AIAgentUITests/ComputerUseTests'
groups=[['DocumentActionTests','NativeNavigationProvenanceTests'], ['AXElementMapFakeTreeTests'], ['LiveOverlayModelTests'], ['LiveSessionGlueTests'], ['ControlBarPlacementTests','GuardCardGeometryTests'], ['ScreenStateProviderTests','ScreenStateRound3Tests','ScreenStateRound4Tests']]
failed=[]
for i,group in enumerate(groups):
    names=[]
    for stem in group:
        text=(dir/(stem+'.swift')).read_text()
        names += re.findall(r'@Test\b.*?\bfunc\s+(\w+)\s*\(',text,re.S)
    if not names:
        raise ValueError(group)
    filter='|'.join(names)
    cmd=base+([] if i==0 else ['--skip-build'])+['--filter',filter]
    log=Path('/private/tmp/cu-native-final-%02d.log'%i)
    with log.open('w') as f:
        proc=subprocess.Popen(cmd,env=env,stdout=f,stderr=subprocess.STDOUT,start_new_session=True)
        try:
            code=proc.wait(timeout=120 if i==0 else 45)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid,signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid,signal.SIGKILL)
                proc.wait()
            code=124
            f.write('\nBATCH TIMEOUT\n')
    output=log.read_text()
    summary=[line for line in output.splitlines() if 'Test run with' in line or 'recorded an issue' in line or 'error:' in line]
    print(f'{i:02d} {group} selectors={len(names)} exit={code}\n'+ '\n'.join(summary[-8:]),flush=True)
    if code or 'Test run with 0 tests passed' in output:
        failed.append((i,code))
print('Failed batches:',failed,flush=True)
raise SystemExit(bool(failed))
