# Desktop branch handoff

Work in `/Users/muhammadabdullah/Developer/ai-agent-desktop-reliability` on
`codex/desktop-reliability`. **Claude owns merges into main. Do not push or merge
into main, and do not rebase/amend/force-push shared commits at or below e4a7046
or ec987bd.** Owner edits in the original checkout are not ours to change.

Claude's checkout is `/Users/muhammadabdullah/Developer/ai-agent-environment`,
branch `feat/agent-environment-phase-a`. Main is now `9eafcea`, advanced independently.
This integration includes main through snapshot `8df2323` only and preserves that
AgentVM work alongside the desktop fixes. Production integration HEAD is `cb190e7`. Necessary overlaps are `main.py`, `core/orchestrator.py`, `gemini_client.py`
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

Latest native/task checkpoints (heads read from root `git for-each-ref`):

| Branch (`codex/` prefix) | Head | Purpose |
|---|---|---|
| desktop-build-verification | cb190e7 | Current same-path native candidate |
| desktop-workspace-layout | d6b9521 | Workspace sizing and chrome before hosting |
| desktop-composer-layout | 87e7b8c | Empty/resized native composer measurement |
| desktop-composer-proposals | ad52e4d | Proposal sizing independent of rendered bounds |
| desktop-chat-layout | be71e58 | Finished/timeline replies skip reveal measurements |
| desktop-local-animation | df71b6c | Timeline visual animation transaction scope |
| desktop-startup-animation-scope | b1b992c | Startup icon parent-transaction regression |
| desktop-card-animation-scope | 7efa08e | Active tool icon animation scope |
| desktop-workspace-settings | 7dc4085 | Toolbar route to inline workspace Settings |
| desktop-settings-routing | 046d13c | Guarded Settings menu and ⌘, routing |
| desktop-settings-inline-only | 5768940 | Remove standalone scene and legacy Settings window routes |
| desktop-settings-inline-tests | 1e7527a | Inline-only navigation/source-route regressions |
| desktop-workspace-viewport | 916596e | Opt-in numeric geometry/animation probe |
| desktop-steering-control | ad0b4aa | Existing CU feedback priority, test-only |

Refresh heads with `git for-each-ref --format='%(refname:short) %(objectname:short)' 'refs/heads/codex/desktop*'`.

## Current limits

- The owner approved the separate encrypted branch journal and the signed app
  launched Ready. The new journal is 0600 with 12 `audit-sealed-v2` records at the
  latest root check. Original audit bytes and mismatch #10175 remain preserved;
  root freshly verified SHA-256
  `a41e4ca8f5181168b4b62d24e095ef7f731c0e4e99e54962a8ad808943029c9e`.
  Do not truncate, repair, bypass verification or silently change either journal.
- P1 usage/deadline capabilities are live. P2 receipts and P8 signing foundations
  remain unadvertised/unwired. P2 undo, P5 steering and signed-auth default are
  not complete. Existing computer-use feedback/control is live with 185 focused
  checks after test-only `ad0b4aa`; this does not enable general mid-run chat steering.
- The loop-lag p99 target of 50ms has a preserved 102.144ms miss; there is no
  two-hour soak proof. Optional synchronous debug trace writes are a separately
  measured blocking path. Do not turn tiny passing probes into release clearance.
- The confirmed chat drift came from startup/timeline/tool repeat-forever state
  transactions reaching parent layout. Motion is now local to visual shapes;
  actual native parent probes reproduced RED then GREEN. Animations and Reduce
  Motion remain supported. Earlier fixed-launch evidence settled after five
  changes at 879 × 720 versus 64 drifting changes; the latest Settings probe hit
  its cap during host resize with parent animation zero and is a separate observation.
- The standalone SwiftUI Settings scene, orphan SettingsSceneView, legacy
  AppNavigation window hooks/state/selectors and unused inWindow argument are
  removed. Onboarding/Terminal deep links use the same guarded inline controller.
  The signed candidate reopened Ready; CUA verified gear and ⌘, opening inline
  General/Done under the same Timeline window, Connected with animations ON.
  The source-route regression verifies absence of legacy routes.
- Stage Manager OFF still reproduced the chat bug; it was restored ON and
  confirmed. The system-wide black-outline cause remains unconfirmed.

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
Its assembly/signature/resource checks pass and the approved branch journal reaches
Ready. Latest exact source `cb190e7`: debug product **18.17 s**
(`/tmp/desktop-inline-only-product.log`), **71 selected native tests passed
in 0.886 s** (`/tmp/desktop-final-focused-native.log`). Temporary selection used
12 files including IntegrationSupport and NavigationWiring; the manifest was restored.
Release **passed in 120.83 s at `5edfea3`**
(`/tmp/desktop-settings-final-release.log`), before the final scene-only removal.
Latest debug and 71 tests cover removal; a newer release result is not claimed.
Earlier release snapshot `b2d2bb0` passed in 111.95 s.

Python snapshot `1626568`: **7,287 passed, 8 skipped, 0 failed** across all 7,295
normally collected tests in three isolated processes, no files excluded; all
processes exited 0. Python production code is unchanged since; later native checks
are separate. Historical failures and load p99 misses remain documented. Earlier
benign model QA returned “Desktop response check passed.” in 2.2 s before the final
scope/Settings changes. Fresh QA at `5edfea3` returned “Animation and settings check
passed.” in 3.1 s, with Thinking 3.0 s, after animation scope fixes but before the
standalone Settings removal; the final candidate separately passed live inline Settings checks. These are individual samples, not an SLO or
full live acceptance. No two-hour soak or P2/P5/P8 completion is claimed.
