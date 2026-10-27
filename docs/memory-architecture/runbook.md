# Memory architecture runbook (recovery and turning things off)

Session 7, spec §25 and deliverable 13. For whoever is fixing the app when something in the
memory architecture misbehaves. Nothing here weakens a security invariant: turning an optimization
off never changes a permission, and none of these steps lifts a blocked path.

## 1. Where the state lives

| What | Where | Notes |
|---|---|---|
| Manifests, artifacts, archived results, run checkpoints, effect journal, flags, window floors, procedures, semantic results | `<memory_root>/arch.db` (+ `-wal`, `-shm`) | `memory_root` defaults to `~/Library/Application Support/AIAgent/memory` (`AI_AGENT_MEMORY_ROOT` overrides). Always-blocked for `files` and the shell. 0600 file, 0700 folder. |
| Its key | the memory master key (Keychain) → purpose key `memory-arch` | Every row is AES-256-GCM with AAD `table:row_id`. A moved or swapped ciphertext fails closed. |
| Conversations, long-term memories | the existing memory store (unchanged) | Session 7 adds no table to it and no migration. |
| Audit log | unchanged | Never rewrite it (CLAUDE.md). Nothing in this runbook touches it. |

## 2. Turning an optimization off

- **From the app:** `arch.flags_set {name, enabled}` (UI-only). The choice is stored encrypted in
  `arch.db`. Turning one off takes effect from the next prompt.
- **At launch (recovery):** start the backend with `AI_AGENT_ARCH_DISABLE=name[,name…]`, for
  example `AI_AGENT_ARCH_DISABLE=adaptive_compaction,artifact_capture ./scripts/start_latest_app.sh backend`.
  This is read from the launch process only, never from `.env` (A-17). A forced-off flag shows
  `forced_off: true` and can't be turned on from the app until the backend restarts without it.
- **Names:** `structured_context`, `adaptive_compaction`, `semantic_reuse`, `procedures`,
  `incremental_recompute`, `artifact_capture`, `durable_runs`. Also `provider_caching` and
  `prefix_scheduling`, which are `available: false` (not built) and always off.
- **Automatic:** a failure inside an optimization trips its breaker for this process. It turns off,
  `stopped_reason` records why, and work continues with the same model and effort. It never retries
  in a loop. Restarting the backend clears the breaker. Turning the flag on again from the app also
  clears it.

What each one does when off:

| Flag off | Effect |
|---|---|
| `structured_context` | The previous prompt layout. The owner's words are still never cut. |
| `adaptive_compaction` | No automatic compaction. Compact Now on a running task is refused ("Compaction is turned off right now."). Compact Now on an idle chat still works, because it archives nothing. |
| `artifact_capture` | Large tables read by `files` are returned as text, as before. Existing artifacts stay readable (with grant re-checks). |
| `durable_runs` | Runs live in memory only, as before. Saved checkpoints stay in `arch.db` but aren't restored. |
| `procedures`, `incremental_recompute` | Plans run without reuse; procedures aren't offered. |
| `semantic_reuse` | Already off by default. |

## 3. `arch.db` can't be opened (corrupt file, lost or changed key)

The backend still starts. `build_memory_architecture` logs `memory architecture store unavailable`
and degrades to the old behaviour: no manifests, no artifacts, no archive, no durable runs. Then
`context.compact` isn't registered, so the app hides Compact Now.

To recover:
1. Quit the app and stop the backend (`./scripts/start_latest_app.sh stop`).
2. Move the three files aside (don't delete them while diagnosing):
   `mv "<memory_root>/arch.db"{,-wal,-shm} "<somewhere safe>/"` (skip a missing `-wal`/`-shm`).
3. Start again. A fresh `arch.db` is created on first use.

What is lost with the old file:
- **Manifests:** only diagnostics.
- **Artifacts:** the model reads the source file again.
- **Archived tool results of runs that were compacted:** `read_archived` answers "no archived
  result with that id here". The run's own words and every model turn are unaffected.
- **Saved run checkpoints:** those runs don't come back after a restart.
- **Procedures, semantic results, flags:** flags return to their defaults.

Conversations and long-term memories are not in `arch.db` and are unaffected.

A changed Keychain master key makes `arch.db` unreadable (by design: `a_wrong_key_reads_nothing`).
Restore the key, or recover as above.

## 4. After a crash or force-quit

- Runs that were working come back **STOPPED** with "The app closed while this agent was working".
  Resume continues from the exact saved conversation. Rewind still works. No approval, grant or Full
  access comes back. Cards are asked again.
- A step that was in flight is recorded as outcome-unknown (INDETERMINATE). On Resume the agent is
  told so in plain words. The first identical repeat of that effect is held once, so the agent checks
  what happened before redoing it. Check the files or output the step touched before allowing a
  repeat.
- Nothing is replayed automatically, and no bill is claimed exactly once (provider charges for a lost
  response may still apply).

## 5. Compaction questions

- "Did it delete anything?" No. Archived results are exact copies in `arch.db`. The model reads them
  back with `artifact action=read_archived`, and the timeline says each time it happened.
- "It said Nothing to compact yet." The task had no finished result large enough to be worth storing,
  and the newest exchanges are always kept.
- "It said this is a temporary chat." Memory-off and ephemeral chats never write archives, by
  design.
- Each decision (outcome, reason, token counts and economics, never content) is logged in
  `arch.db` (`compaction_log`).

## 6. Rolling back

- **Feature rollback:** turn the flag off (section 2). Nothing else changes.
- **Code rollback** to a build without Session 7: `arch.db` is simply unused, and no other store has
  a Session 7 schema change. The recent-window change (fixed 20-message epochs) is behaviour only.
- **Schema:** `arch.db` records its schema version. A newer schema opened by an older build is
  refused (store unavailable, section 3), never rewritten. Data is never destroyed by a rollback.
