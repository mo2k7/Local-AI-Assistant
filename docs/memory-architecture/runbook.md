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

## 7. Owner-supervised M11 run

The owner authorized a live quality and cost benchmark of **at most $15**, on one condition (his
words): "let me setup the api key and it needs to be done in my supervision". Nobody else starts
it. Nothing here runs live unless the owner is at the terminal and types `RUN`.

**1. Check it offline first (no key, no network, no spend):**

```bash
poetry run python -m tests.benchmarks.m11 --dry-run --trials 1
```

It prints the plan, runs every case on the real backend with recorded mock responses behind the
same budget wrapper a live run uses, and writes `report.md` and `report.json` to a
`m11-dry-run-<time>` folder under the system temp folder. The report is marked DRY RUN and its
costs are simulated.

**2. The live run (owner present):**

1. The owner puts the key in the environment (`export GOOGLE_API_KEY=…`) or in the install's
   `.env` (the only place the backend reads it from; never a parent folder).
2. From the repository root:
   ```bash
   poetry run python -m tests.benchmarks.m11            # defaults: gemini-3.6-flash, 2 trials, A,B,C
   ```
   Options: `--model`, `--trials`, `--arms A,B,C`, `--cases id,id`, `--cap` (at most 15),
   `--out`.
3. It prints the plan first: model, arms, cases, trials, the PriceCatalog estimate (about $3.25
   per trial for all nine cases on gemini-3.6-flash, so about $6.50 for the default two trials),
   the worst case if every call used its whole output window, and the cap.
4. It asks: `Type RUN to spend up to $15.00 on live Gemini calls (anything else cancels)`.
   Anything else cancels with nothing sent. It refuses outright without an interactive terminal,
   without a key, or with a cap above $15.
5. The report goes to `docs/memory-architecture/m11-results/live-<time>/`.

**What protects the $15 (in code, not by convention):**

- `HardBudget` (`core/evaluation/budget.py`) holds the cap, which can never exceed the authorized
  $15. Before any model call it reserves that call's worst case: every input token uncached at
  the model's highest input rate, plus the request's whole output window (thinking included) at
  the highest output rate. The call starts only if spent + every in-flight reservation + this
  worst case fit under the cap. Concurrent calls can't jointly overshoot.
- `BudgetedClient` (`adapters/llm/budget_client.py`) wraps every google-genai client the benchmark
  backend creates (generate, stream, async generate, embeddings). Free reads (`models.list`,
  `get`, `count_tokens`) pass through. Anything else on the client is refused, so an unreviewed
  path can't spend.
- After each call the reservation is settled to the real cost (usage priced by the one
  PriceCatalog). A failed call, or a stream stopped before its usage arrived, is charged its full
  worst case, because it may have been billed. Such calls are kept out of the C-vs-B comparison.
  Embeddings report no usage and are charged a size-based estimate.
- At the first refused call the run stops (no retries). The report records what never ran and
  why.

**Isolation:** each (trial, arm) runs its own in-process backend under a fresh temporary folder:
- a throwaway `HOME` and every store under it;
- inherited `AI_AGENT_*` settings scrubbed;
- an in-memory master key, so the owner's Keychain is never touched;
- a temporary Trash;
- one granted folder per case.

Every case is read-only, and no approval is ever given. A case that asks for a card fails with
that reason. The owner's app, memory and audit log are never touched.

**What the report shows** (spec §24):
- the arms side by side: A naive, B ordinary caching, C complete, including semantic reuse;
- per task family: passes, cost per completed task, failed-task spend, latency p50/p95, and
  input/cached/output tokens;
- paired C-vs-B cost ratios with their range, only where quality held in every B and C trial;
- cold vs warm workloads;
- the task classes qualified to turn semantic optimizations on;
- labelled modeled projections for 1k/5k/10k tasks with their assumptions;
- limitations (one model configuration, never "all models").

Turning `semantic_reuse` on in the app afterwards is a separate, owner-approved change, only for
the qualified classes.
