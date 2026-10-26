# Desktop branch handoff

Work in `/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability` on
`codex/desktop-reliability`. **Claude owns merges into main. Do not push or merge
into main, and do not rebase/amend/force-push shared commits at or below e4a7046
or ec987bd.** Owner edits in the original checkout are not ours to change.

Claude's checkout is `/Users/muhammadabdullah/Developer/ai-agent-environment`,
branch `feat/agent-environment-phase-a`. Main advanced independently to 8df2323;
the desktop compatibility merge preserves that AgentVM work and the newer desktop
fixes. Necessary overlaps are `main.py`, `core/orchestrator.py`, `gemini_client.py`
and native `AppState.swift`; preserve parallel tools, resource sampling,
`function_calls`, usage/deadline wiring and parent-bound worker IPC authority.

## Branches

| Branch (`codex/` prefix) | Purpose |
|---|---|
| desktop-reliability | Integration and local decision website |
| desktop-control | IPC/control isolation and prompt admission |
| desktop-resources | Bounded workers, storage, history and browser work |
| desktop-native | Primary native workspace, compact panel and chrome |
| desktop-load-completion | Dedicated lanes, overload/recovery and cancellation fixes |
| desktop-deadlines | Audited approval deadlines and real provider usage; mypy fix included |
| desktop-workspace | Sessions sidebar, inspector and approval-safe navigation |
| desktop-owner-auth | Canonical signatures and isolated native signing foundations |
| desktop-tasks-receipts | Reviewed sealed receipt/journal foundations; features off |
| desktop-test-fixtures | Parser samples outside the blocked install folder |
| desktop-handoff-docs | Website evidence/status corrections |
| desktop-main-compat | Merge from main; parent-bound parallel tool notifications |
| desktop-startup-diagnostics | Actionable audit-integrity startup error |
| desktop-browser-test-isolation | Copied temporary WebKit program; owner-home denial retained |
| desktop-multicall-replies | Complete model replies on every early continuation |
| desktop-scheduler-isolation | Private run ownership and shared resource caps |
| desktop-build-verification | Same-path native build/cache verification |

Refresh heads with `git for-each-ref --format='%(refname:short) %(objectname:short)' 'refs/heads/codex/desktop*'`.

## Current limits

- The owner authorized launching the updated app. Its backend fails closed on
  the existing audit hash-chain mismatch at event #10175. Original history is
  untouched. A required choice about a separate encrypted branch journal is
  pending; do not truncate, repair, bypass verification or silently switch logs.
- P1 usage/deadline capabilities are live. P2 receipts and P8 signing foundations
  remain unadvertised/unwired. P2 undo, P5 steering and signed-auth default are
  not complete.
- The loop-lag p99 target of 50ms has a preserved 102.144ms miss; there is no
  two-hour soak proof. Optional synchronous debug trace writes are a separately
  measured blocking path. Do not turn tiny passing probes into release clearance.
- System-wide black outlines remain unexplained. Read-only AppKit queries show
  increased contrast, reduced transparency and reduced motion all false. No
  system setting was changed; native chrome cleanup proves only app-local work.

## Evidence and continuation

The loopback website is <http://127.0.0.1:8766/>. Its
[`IMPLEMENTATION.md`](../design/desktop-reliability/IMPLEMENTATION.md) records
scope and verification. Root logs are in `.build/`; native logs are in `/tmp/`.
Use actual final exit statuses, not progress dots. The original worktree's
`.venv/bin/python` is the shared Python 3.13 interpreter. New tests keep Python,
native frameworks and browser data in disposable homes and retain owner-home,
Keychain and proxy restrictions.

Native cache `/tmp/desktop-native-swift` is built from the same-path
`ai-agent-desktop-workspace` checkout on `codex/desktop-build-verification`.
Do not overwrite a running bundle. Build/assemble/sign before switching the
idle app. A successful build is not proof of a working backend or live Touch ID.

The latest signed candidate is `AIAgentDesktopPreview.app` under
`~/Library/Caches/com.aiagent.AIAgentApp/checkouts/2887d47180d79a30abfbf8750519c07fede729789b2be111d2f2bff8d8cf7176/`.
Its assembly/signature/resource checks pass. Native debug plus140 selected tests
and the selected-SDK release build pass. The final Python manifest partitions
every normally collected test into three isolated processes; see
`.build/desktop-final-shards-summary.json` for actual exit statuses and totals.
Final result at source1626568: **7,287 passed,8 skipped,0 failed** across all7,295
normally collected tests. No test files excluded; all three processes exited0.
