# Backend handoff — local main merge, 2026-10-26

## Current state

The owner explicitly requested: "merge everything into main for now dont push".
That supersedes the earlier prohibition on a local main merge for this snapshot.
All current backend implementation work, including partial WP0.7 and the final
endpoint fix, is merged into local main at **f40848b**. Its feature parent is
**4c95026** on `codex/backend-p0-wp0.7-local-ipc-pairing`; the verified integration
branch `codex/backend-plan` is also an ancestor. The previous main was `1d984a4`.
This follow-up handoff is committed separately on main.

Nothing was pushed and no product app was launched. Existing owner changes to
00-architecture.md, CODEX-PROMPT.md and README.md remain uncommitted, and the
owner's new 10-phase9-access-levels-agent-home.md remains untracked, just as before.
Their additions were preserved when restoring the temporary integration stash.

The owner's P9 amendments use A-24–A-33. To avoid an ID collision, the existing
administrator-command policy is now **A-34**, with active references updated.
Historical WP evidence retains the old A-24 numbering; behavior is unchanged.
P9 is a pending owner plan, not implemented by this merge.

## Completion and limitations

Eight P0 packages are complete: WP0.1, WP0.1b, WP0.2, WP0.3, WP0.4, WP0.5,
WP0.6 and WP0.8. **WP0.7 is partial. P1–P8 remain outstanding.** All 62 UI
stubs remain; this merge does not mark the backend production-ready or expose
an unfinished pairing feature.

The partial pairing checkpoint includes per-launch secret handoff, sealed
pairing storage, listener boundaries, metadata-only protocol traces, TLS
provisioning repairs, reconnect generation fixes and a shared secure iPhone
endpoint policy. Its generic live-process controller is deliberately uncomposed.

Key source commits:

- `cd28516`: bring verified integration/main sync into pairing branch, preserving
  metadata-only traces, bounded parsing and credential-safe hashed identifiers.
- `b492b47`: IPv6 TLS SANs, macOS LibreSSL compatibility and invalid cert/key repair.
- `a384884`: reviewed uncomposed controller and authenticated reconnect preservation.
- `4c95026`: tested secure remote endpoint policy and amendment ID reconciliation.
- `f40848b`: owner-authorized local main merge of all current backend work.

## Actual verification

Full main-sync verification before the partial pairing follow-ups is documented
in MAIN-SYNC-2026-10-26.md (all checks exited zero):

```text
6826 passed, 8 skipped in 801.87s
All checks passed!
Success: no issues found in 211 source files
1749 native tests passed
Debug/release Swift and Xcode builds succeeded
```

Those full results describe the earlier integration tree, not this incomplete
WP0.7 checkpoint. No final full Python/native/release/Xcode matrix was rerun for
WP0.7 or this requested WIP merge.

Latest native regression GREEN on the exact merged runtime sources (exit 0;
.build/backend-evidence/wp0.7-native-sprint-green.log in the backend worktree):

```text
Build complete! (145.91 secs.)
Test run with 34 tests passed after 2.511 seconds.
```

These tests cover complete reconnect/launcher suites and the remote endpoint
policy, including a local plaintext server receiving no authentication message.
The preceding RED really delivered a synthetic auth.hello to the local fixture.
macOS tests do not compile the iOS-only connection wiring; iOS build verification
remains outstanding. No real owner Keychain or app was used.

Checks executed directly against the merged main checkout, using the backend
Poetry environment, fake HOME and local fixtures:

```text
Initial focused run: 1 failed, 175 passed in 7.86s
Final focused run: 176 passed in 6.55s
Ruff: All checks passed!
Mypy: Success: no issues found in 214 source files
```

The initial structural test failed because main retained eight empty untracked
legacy tool directories, not because tracked sources differed. Each was checked
to be empty, non-symlink and untracked, then moved without deleting content to:

`/Users/muhammadabdullah/Developer/ai-agent-backend/.build/backend-evidence/main-empty-tool-dirs-qmwssjkr/`

The backup includes restore-map.json. No source/test was weakened. The same
complete focused selection passed on rerun. Logs:

- `.build/backend-evidence/local-main-merge-focused.log`
- `.build/backend-evidence/local-main-merge-focused-final.log`

Earlier test-first trace/controller/TLS evidence remains in WP0.7.md and ignored
.build/backend-evidence logs. The controller's 21 tests include exact owner intent,
audit ordering, cancellation, serialized delayed disk writes and bounded start/drain
work. A separate read-only review found no further concrete controller blocker in
its narrow inspection; that does not validate the missing real listener adapter.

Git ancestry checks proved both backend branches are included in main. A source
diff proved main and the tested feature branch have identical agent_host, ui,
tests, schemas, scripts and dependency files. Owner document edits are preserved.
All verification processes have completed.

## Resume requirements

1. Keep working in /Users/muhammadabdullah/Developer/ai-agent-backend. The separate
   infra-audit worktree remains outside this task. Never push or launch the app.
2. Read current CODEX-PROMPT.md, CLAUDE.md and binding plan/amendments. Owner P9
   plan edits currently remain only in main's uncommitted working tree; preserve
   them, and reconcile their authoritative status before implementing that plan.
3. Complete iOS sealed credential migration: one versioned endpoint+token item in
   device-only Keychain, injected fake tests first, verified readback before
   deleting legacy UserDefaults, no plaintext fallback on failure, preserved
   prior credentials on update failure and cleared reconnect authority on disconnect.
4. Fix TLS identity. The existing remote delegate anchors a peer-supplied leaf;
   it is not authenticated pinning. Local WSS needs the exact provisioned cert
   carried with its launch endpoint/generation. Require leaf identity plus host/
   date checks, test real hermetic handshakes, redirects, rotation and reconnect;
   remote self-signed enrollment needs authenticated out-of-band identity, not TOFU.
5. **PA-25 remains unanswered:** does pairing continue through the existing
   background daemon after the Mac app closes, or stop with the app? The owner
   question is pending. Generic continue/speed/merge requests are not an answer.
   Do not choose lifecycle/restoration policy or silently remove background access.
6. Implement the real synchronous listener-fencing adapter, cross-process/durable
   authority and composition under that lifecycle. Fake-listener tests do not
   establish restart safety; do not advertise pairing before actual completion.
7. Build the iOS scheme with an isolated environment, no launch. Finish WP0.7,
   run and record all required full verification gates, then proceed through the
   remaining plan in order. The local snapshot merge does not waive quality gates.

The overarching goal tracker still reports paused; only user/system can resume
its tracker state. The backend implementation objective has not been achieved.
