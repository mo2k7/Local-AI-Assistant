# NN · Phase title

> Template for phase specs. Every section is required; write "None" rather than dropping one.
> Audience: an implementation agent (Codex) with repo access and no other context. Be exact:
> real paths with verified line numbers, full signatures, and named tests. Never write "etc." or
> "as needed".

## 1. Outcome
What the owner can do afterwards that they can't today. Which UI surfaces come alive, and which
`STUB(Txx)` markers go (file:line from `handoff/status/STUBS.md`).

## 2. Scope
In scope (bullets). Out of scope (bullets, each pointing to the phase that does it).

## 3. Preconditions
Phases and WPs that must be merged first, and the `features` the app needs before enabling this.

## 4. Decisions applied
The D-xx entries from `00-architecture.md` this phase implements, and how. Any finer-grained
decision this spec makes, as numbered `Pn-Dk` items with a one-line rationale.

## 5. Current code (verified)
The exact code paths this phase changes or depends on, as `path:line` plus a 1–3 line summary of
what each does today. Verify every reference against the current tree.

## 6. Design
### 6.1 Contracts (Ring 0)
Full Python for new types and ports: `@dataclass(frozen=True)`, `Protocol`, `Literal`, with
docstrings. Note anything that must stay stdlib-only.
### 6.2 Core (Ring 1)
Services and use cases: class and function signatures, the algorithm in numbered steps,
invariants, and which ports they call.
### 6.3 Adapters (Ring 2)
Files, classes, signatures, persistence format (`schema_version`, field table, AAD, caps) and the
migration algorithm.
### 6.4 Composition
Exact insertion points in `main.py` / `composition.py` (function plus line), constructor wiring,
and handler registration lines.
### 6.5 Concurrency and failure modes
A table: situation → behaviour → test. Cover crash mid-write, damaged store, concurrent windows,
disconnect, timeout, restart, old app, old backend.

## 7. Wire contract
For each method: a params table, a result table, JSON examples (these go into
`docs/redesign-protocol.md` as `<!-- example: -->` blocks), errors (reason → when) and idempotency.
For each event: domain/action, request-scoped or broadcast, payload table, ordering guarantees.
State backward compatibility explicitly.

## 8. Security analysis
A table: threat → mitigation → test file::test name. Then "What the UI must NOT do" and "What the
model can and cannot reach".

## 9. Work packages
Each WP is one PR. For every WP:
- **WP N.k · Title** (size S/M/L, depends on …)
- **Files.** Create / modify, each with what changes.
- **Steps.** Ordered and concrete. Write the security tests first.
- **Tests.** File::test name, each as one line *Given / When / Then*. Include negative and
  regression cases.
- **Acceptance.** Commands to run and the observable results.

## 10. App integration (Swift)
- Which `STUB(Txx)` markers are removed (file:line).
- New `IPCClient` methods (exact Swift signatures), `Decodable` payload structs (field mapping
  to the wire) and `RunEvent` mapping.
- Feature gating: which `features` key enables what. The fallback stays the existing honest
  unavailable state.
- Swift tests (`ui/Tests/AIAgentUITests/...`), named.
- Keep every redesign rule in `handoff/status/CONFLICTS.md`. Never weaken a Swift security test.

## 11. Rollout and compatibility
New app + old backend; old app + new backend; migration order; downgrade (what happens to sealed
files if an older backend reads them).

## 12. Definition of done
This phase's checklist, on top of `00-architecture.md` §8.

## 13. Open questions
Only questions that genuinely need the owner. Default answers are allowed if clearly marked. An
empty list is best.
