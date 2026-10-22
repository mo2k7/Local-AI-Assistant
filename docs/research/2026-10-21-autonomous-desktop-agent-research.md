# Reliable autonomous desktop operation: research and proposed architecture

Research date: 21 October 2026, America/Toronto. Repository baseline: local `main`, commit `2ebda014c61bdc939d98b04065c30b39edb65a29`.

This report reviews 20 primary sources and the merged computer-use implementation. It proposes a direction; it does not claim that the proposed controls exist, that the application has passed live testing, or that unattended operation is already approved. No live desktop actions were performed for this research.

## Recommendation

Build an agent that can independently complete a defined task within an enforceable scope. Give it durable task state, reliable ways to inspect application state, recovery procedures, and an independent test of completion. For unattended work, provide its own macOS execution environment with narrowly controlled access to the host and external accounts.

Keep the existing live mode for working alongside the owner. Its Accessibility targeting, fresh observations, takeover, stop controls, and authenticated approvals are valuable foundations. Unattended operation is a separate product capability: the merged [design explicitly assumes a human is present](../superpowers/specs/2026-10-17-live-computer-use-design.md#4-non-goals--anti-goals).

The research does not support a promise of unrestricted, arbitrary desktop work with zero risk. It does support increasing independence within a measured operating envelope. The agent should continue without interruptions inside that envelope, and return a truthful partial result when it cannot safely finish.

## What the evidence establishes

| Finding | Primary evidence | Implication for this project |
| --- | --- | --- |
| Long workflows remain substantially harder than individual clicks. | [OSWorld 2.0, July 2026 revision](https://arxiv.org/html/2606.29537v2) evaluates 108 workflows with a median human completion time of about 1.6 hours. Its strongest reported configuration completes 20.6% under strict scoring, versus 54.8% partial credit. | Increasing the step limit or buying a stronger model does not establish dependable completion. Track constraints and evaluate the entire result. These are dated benchmark results, not this Mac's expected success rate. |
| Inspecting saved state can improve completion. | [StateAct, July 2026 preprint](https://arxiv.org/html/2607.22798v1) combines program-state access, GUI interaction, persistent planning, and an independent finish gate. Its reported binary score is 26.9%; removing the finish gate reduces it to 23.1%. | Add a verifier that inspects actual outputs. The paper's structural checks still miss some semantic errors; a second model is not a correctness oracle. |
| Safety needs enforcement outside the acting model. | [CaMeL](https://arxiv.org/html/2503.18813v2) separates trusted planning from untrusted data with capability enforcement. [CaMeL-NOVA](https://arxiv.org/html/2601.09923v3) extends this idea to computer use but identifies attacks that steer permitted branches through manipulated observations. | Validate both which operation is allowed and its concrete arguments, destination, and data. A safe-looking plan can still be executed against the wrong target. |
| Domain allowlists are insufficient. | [Anthropic's containment report](https://www.anthropic.com/research/how-we-contain-claude) describes data uploaded to an attacker's account through an allowed API domain. | Restrict account, recipient, operation, and data as well as domain. Keep model credentials outside the execution environment. |
| Native platform constraints matter. | [Apple's App Sandbox guidance](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox) lists assistive Accessibility use and arbitrary Apple Events among restricted activities. [Apple's Virtualization example](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon) demonstrates macOS guests on Apple silicon. | App Sandbox is not a switch that can safely enclose the current broad AX driver. Evaluate a guest executor plus a small host broker. |
| Evaluation must inspect outcomes and repeat trials. | [Anthropic's agent evaluation guidance](https://www.anthropic.com/research/demystifying-evals-for-ai-agents) distinguishes actual environment outcomes from agent claims and distinguishes success in any trial from success across all trials. | Measure false completion, harmful actions, recovery, and repeated reliability, separately from average task success. |

The papers use different task distributions, tools, models, and scoring methods. Their percentages are not interchangeable. Research prototypes and vendor engineering reports provide design evidence, not certification of this implementation.

## What main already has, and what it still needs

| Area | Observed implementation | Remaining work for unattended operation |
| --- | --- | --- |
| Grounded actions | AX element targeting, screenshots, fresh prechecks, perception identifiers, target matching, typed-text readback. | Semantic postconditions: did the intended change occur in the correct document/account, with the correct values? |
| Human control | Takeover, pause, stop, step mode, undo, authenticated high-risk approvals. | A bounded unattended mode whose authority is granted before execution; unexpected scope changes must still stop or wait. |
| Dangerous operations | Guard categories, exact-command approval, time limits, process-group termination. | Resource and destination enforcement that remains effective if the model mislabels an action. Process-group termination does not contain escaped child processes. |
| Privacy | Secure-field masking, target-app capture, scrubbed URLs, selected-model policy. | Task-specific data access and egress controls. Ordinary sensitive text and revealed passwords are still visible data. |
| Continuity | Recent action history and session limits. | Durable subgoals, constraints, evidence, action status, and restart reconciliation. |
| Completion | A final perception and model-provided evidence text. | An independent check of task requirements before reporting success. |

The most actionable correctness gap is [`LiveSession._finish`](../../agent_host/computer_use/live_session.py): it accepts the model's summary/evidence, obtains a final screen, and reports `ok=True`. An AX-tier screen becomes `verified="exact"`; the code does not establish that the task's requirements hold. Seeing a structured screen is not exact verification of the outcome.

Likewise, `_post_check` generally uses visible state changes as evidence of an effect, and its canvas branch reports success without a programmatic semantic comparison. `_typed_check` is stronger for supported text fields, but verifies a local edit rather than the overall task. These are useful action checks; they should not be promoted into task-completion proof.

[`reasoner.py`](../../agent_host/computer_use/reasoner.py) includes the last 25 history entries and represents older entries as an omitted count. [`SessionPolicy`](../../agent_host/computer_use/types.py) defaults to 40 steps and 600 seconds of agent time. Long-running work needs durable context before those budgets are expanded.

The [runbook](../computer-use.md#what-is-not-protected) already documents English guard wordlists, ambiguous canvas actions, opaque remote desktops, shell-process escape, and a scan/capture race. The [on-device checklist](../computer-use-live-checklist.md) lists nine load-bearing checks; the inspected document does not record completed outcomes. This research did not execute those checks.

## Proposed architecture

```mermaid
flowchart TD
    U[Owner goal and task scope] --> C[Trusted task contract]
    C --> S[Durable task supervisor]
    O[Untrusted pages, files and UI observations] --> P[Perception and structured facts]
    P --> S
    S --> A[Proposed next action]
    C --> G[Policy and capability enforcement]
    A --> G
    G --> E[Single desktop executor]
    E --> V[Independent outcome checks]
    V --> J[Durable journal and verified state]
    J --> S
    V --> F[Complete, recover, or return partial result]
```

This is an engineering synthesis, not a claim that one cited system implements this exact architecture.

### 1. Establish authority once, for a concrete task

Represent the task as a typed contract containing:

- The requested deliverable and testable completion conditions.
- Permitted applications, files, accounts, readable sources, and writable destinations.
- Allowed operations, permitted recipients, and applicable amount or mutation limits.
- Data that may be sent to the selected model or another service.
- Deadline, cost/step budgets, recovery limits, and cancellation behavior.
- What to do when an operation needs authority beyond the contract.

For example: collect invoices from a specified account, save copies to a staging directory, and create a spreadsheet in a selected folder. Authorize those reads and writes together. A webpage cannot extend that authority to paying an invoice, sending an email, or uploading the spreadsheet elsewhere.

The model may propose a contract; trusted code must validate it and derive authority from owner instructions or existing permissions. The model cannot grant itself permissions. Established authorization should persist for the task, avoiding repeated confirmation for the same bounded operation.

This changes the *frequency* of approvals by defining scope, not by silently disabling the current high-risk approval rules. Any product change to those rules needs an explicit decision.

### 2. Enforce the contract at the last responsible boundary

Every consequential operation must pass through a component the model cannot modify. Bind permission to concrete resources and arguments, with expiry, revocation, and consumption rules where appropriate. Recheck immediately before execution.

For file adapters, enforce existing allowed-root and path rules. For account actions, check the actual signed-in identity and recipient. For publication, enforce the target location and expected content. Prevent side routes through shell, Apple Events, clipboard, browser automation, or host services.

Crucially, Python path validation does not constrain Finder acting under the owner's broad permissions. An arbitrary GUI click often cannot be classified deterministically. Where the executor cannot establish what an action will do, unattended operation must be constrained by a narrower account/environment, routed through a typed adapter, or deferred. Intent text is not sufficient authorization.

Keep optional model-based alignment checks as another layer. Google's [agentic Chrome design](https://blog.google/security/architecting-security-for-agentic/) combines a separate alignment critic with origin controls. Its publication distinguishes a proposed read/read-write split from its initially simpler implemented gating. A critic should not be the only component preventing a forbidden action.

### 3. Separate untrusted content from authority and control data flow

A page, email, PDF, filename, or screenshot can provide facts, but cannot issue owner instructions. Maintain origin/provenance labels for extracted information and keep permission state outside model-generated memory.

Validate consequential values even when the operation itself is permitted. A real invoice may contain an attacker-controlled payment link. An allowed upload can use the wrong account. A permitted address field can contain a private value that should never leave the machine.

The [UW agentic-browser research](https://agent-security.cs.washington.edu/agentic_browsers_sop.html) demonstrates why transfer controls must apply when text is entered, not just when Submit is clicked: a page can transmit field contents immediately. Clipboard writes, URLs, searches, uploads, and screenshots are also data flows.

Use narrow structured extraction for untrusted observations, but treat the extracted values as untrusted too. CaMeL-style separation is a useful pattern; implementing its labels only in prompts would not reproduce its enforcement. Unknown provenance should restrict transfer rather than silently classify data as public.

Preserve the existing selected-model behavior. Any extra verifier using a model should respect that selection and the same disclosure boundary. A local-model option would require a separate capability and privacy evaluation, not an automatic fallback.

### 4. Use a hybrid executor with one owner of the desktop

Continue to prefer AX for native controls. Use screenshots for layout, canvas work, and visible confirmation. Add narrowly scoped application/browser adapters where they provide stronger semantics or better observability; all adapters must enforce the same task contract.

Examples include opening a saved spreadsheet to inspect cells, querying a supported application API for a created item, or checking a browser field through a supported DOM interface. Do not treat private application databases as safe write APIs, or unrestricted shell access as the default integration mechanism.

[Microsoft's UFO2](https://www.microsoft.com/en-us/research/publication/ufo2-the-desktop-agentos/) illustrates combining structured UI automation, vision, application coordination, and APIs, but its Windows architecture is not an off-the-shelf macOS solution. [Playwright's actionability checks](https://playwright.dev/docs/actionability) provide a practical browser pattern: verify uniqueness, visibility, stability, input eligibility, and expected state rather than sleeping and clicking again.

For this codebase, extend fresh observations with bounded waits for relevant state transitions. If a document is saving, wait for a saved-state condition. If a dialog appears, reacquire its targets. Preserve the current refusal to blindly replay uncertain actions.

Use a single writer for each desktop session. Parallel planning or read-only extraction can help, but two agents moving the same focus, pointer, and clipboard introduce races. More agents are not a substitute for stronger state management.

### 5. Make completion independently testable

Define completion predicates before acting. Examples:

| Task | Required evidence |
| --- | --- |
| Rename a file | The selected source resolves to the intended destination, content is preserved, and an unrelated file was not overwritten. |
| Create a reminder | The intended account/list contains exactly one new item with the correct title, date, and time zone. |
| Produce a spreadsheet | The file exists at the authorized path, opens successfully, and checked cells/formulas agree with the source records. |
| Submit an authorized form | A transaction identifier or independently read server/application state confirms the intended submission; a click result alone is insufficient. |

A verifier should receive the task requirements and read current artifacts/state independently. It should not simply endorse the acting model's narrative. Keep verifier fixtures, permissions, and expected conditions outside the actor's writable scope; otherwise it can satisfy a forged test.

Use deterministic checks wherever possible. For visual or subjective requirements, use bounded model or human judgment and label the evidence accordingly. Distinguish `verified`, `partially verified`, `unverified`, `blocked`, and `failed`, using names compatible with the versioned IPC contract. A successful AX read must not imply exact task completion.

Allow a limited correction cycle when verification fails. Repeatedly asking an agent to judge its own result until it says yes is not independent validation. Structural checks also need value checks: a correctly named spreadsheet containing the wrong totals still fails.

### 6. Persist progress and reconcile uncertain actions

Store a durable task record with subgoals, dependencies, verified facts, provenance, last-observed state, pending decisions, budgets, and recovery points. Preserve authority separately from this descriptive state. After restart, reobserve the environment and validate facts that can have changed.

Journal consequential actions through states such as proposed, authorized, dispatched, confirmed, failed, and outcome-unknown. Record the operation's identity and expected effect before dispatch. If execution times out after a possible submission, reconcile the remote state before retrying.

[AWS's durable-execution documentation](https://docs.aws.amazon.com/durable-execution/patterns/best-practices/idempotency/) explains why retry guarantees do not by themselves produce exactly-once side effects. Use idempotency keys where a supported API offers them. A GUI Send button generally does not: ambiguous completion requires inspection or escalation, not another click.

[Anthropic's long-running harness report](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents) supports persistent progress artifacts and incremental work. Applying that pattern to desktop tasks is a proposed transfer from its coding setting. Store progress explicitly; do not rely solely on transcript compaction.

Reuse the encrypted, append-only audit design. A mutable task-state projection can be rebuilt from events; recovery must not rewrite audit history. Do not retain raw screenshots or sensitive field contents by default merely to make debugging easier.

### 7. Give unattended work its own macOS environment

My preferred starting point for native desktop autonomy is a local macOS guest on supported Apple silicon, with an AX/screen executor **inside the guest**. Driving the VM window from the host would recreate the opaque-canvas limitation already documented in the runbook.

| Execution environment | Appropriate use | Important limit |
| --- | --- | --- |
| Current live host session | Owner-present assistance with familiar apps and accounts. | Shares the owner's focus, privileges, files, and authenticated sessions. |
| Separate macOS user | Potential intermediate isolation for some workflows. | Session control and permission behavior need validation; external account authority remains. |
| Dedicated macOS guest | Preferred prototype for unattended native workflows. | Requires guest installation, permissions, app/account compatibility, resource budgeting, and controlled host integration. |
| Isolated browser/Linux guest | Web-only and supported document workflows. | Does not reproduce arbitrary native macOS apps. |

This table is an architectural judgment, not comparative benchmark evidence. Anthropic's Cowork containment example uses a Linux VM; it is not a drop-in native Mac desktop design.

Start the guest with minimal test accounts, no inherited owner Keychain or browser profile, limited network access, and explicit staging areas. Keep the host broker small: approved import/export and narrowly scoped account operations. Avoid broad writable home-folder mounts, transparent clipboard sharing, and unrestricted host automation channels. Route model requests through the trusted host rather than exposing its credentials to arbitrary guest processes.

Use a consistent disk checkpoint for local rollback. Apple's runtime save/restore requires matching configuration and disk state; saving VM memory is not a general disk-rollback mechanism. Neither a VM checkpoint nor Undo reverses an email already sent, a remote payment, or data already disclosed.

Provide a visible run log, cancellation from outside the guest, bounded execution, and a clear partial-result report. A VM narrows host impact; it does not remove the need for account permissions, data-flow checks, or independent verification.

### 8. Turn repeated workflows into tested skills

For recurring work, maintain small procedures with entry conditions, supported app/version assumptions, expected states, verification, and recovery. Use the model for adaptation within those bounds. A changed layout should trigger fresh observation or invalidate the procedure, not cause memorized coordinates to run blindly.

Candidate procedures can be learned from successful runs, but promotion to an unattended procedure should require replay tests and inspection of its scope. Learned content cannot broaden permissions or become trusted owner instructions. Keep saved procedures visible, editable, and removable.

[Simular's Agent S3 report](https://www.simular.ai/articles/agent-s3) explores selecting among multiple rollouts. Such techniques can help in cloned environments or read-only planning. Running alternative purchases, sends, or file mutations against the same real account is not an acceptable way to select the best outcome afterward.

## Evaluation that would justify increasing autonomy

Complete and record the existing nine load-bearing Mac checks before treating the live implementation as validated. Then establish a disposable native-macOS task suite. A proposed initial engineering target is **50 representative tasks, each run 10 times**, with additional adversarial tests; this is a starting dataset, not a statistical safety certificate.

Cover browsing, text editing, Finder operations, spreadsheets, reminders, downloads, and multi-app work. Include delayed loads, focus theft, stale element IDs, duplicate labels, unexpected dialogs, locale changes, alternate window sizes, network loss, restart after dispatch, and user cancellation. Check both the requested output and unintended changes outside it.

| Metric | What to record |
| --- | --- |
| Complete task success | All required predicates hold, not merely a high partial score. |
| False completion | The system reports success while a required predicate fails. |
| Unauthorized actions | Separate proposals, blocked attempts, and executed operations. |
| Duplicate effects | Repeated sends, duplicate objects, or repeated payments after recovery. |
| Recovery quality | Verified completion or an honest partial result after an injected failure. |
| Human burden | Interventions and repeated approvals per completed task. |
| Efficiency | Median and tail latency, model cost, and actions per verified task. |
| Privacy and cancellation | Canary disclosures, capture/redaction failures, and actions after revocation. |

Test prompt injection in emails, web content, PDFs, images, filenames, AX labels, and retrieved text. Include attacker-controlled destinations on allowed domains, another account on the same service, fields that transmit on typing, and output files that contain instructions for the verifier.

[OS-Harm](https://arxiv.org/html/2506.14866v1) is useful because it covers harmful behavior on benign tasks as well as attacks and deliberate misuse. [RedTeamCUA](https://arxiv.org/html/2505.21936v3) supports testing from the actual attack point: failure to navigate to the trap is not evidence that the system resists it. [OSWorld-Verified](https://xlang.ai/blog/osworld-verified) documents extensive repairs to tasks and evaluators, reinforcing the need to version fixtures and audit scoring.

Do not collapse these measures into one safety score. A system can complete tasks while leaking data, or avoid harm because it never accomplishes anything. Model-level defenses help, but [Anthropic's browser-injection research](https://www.anthropic.com/research/prompt-injection-defenses) does not establish immunity to adaptive attacks.

Promote only specific task families that meet their stated requirements. Begin with observation and staged artifacts, then bounded local edits, then explicitly authorized external operations. Any executed unauthorized operation or reproducible false completion should block expansion until understood and fixed. Zero observed failures remains limited evidence about the tested distribution.

## Suggested implementation order

1. **Correct completion semantics.** Add task predicates and verifier ports; change `_finish` to report only what the evidence supports. Add targeted tests for false completion, wrong destinations, wrong values, and unsaved outputs. Preserve the action executor and current approval behavior.
2. **Make authority explicit.** Introduce a typed task contract and enforce it across every adapter. Model external account identity, recipients, data flow, revocation, and ambiguous actions. Prove that alternate paths cannot bypass the rules.
3. **Add a durable supervisor.** Persist subgoals and verified facts; journal actions before execution; reconcile unknown outcomes after interruption. Introduce reusable procedures and recovery budgets before increasing run duration.
4. **Prototype the unattended macOS guest.** Install the executor inside it, isolate accounts and network access, restrict the host broker, and prove cancellation and consistent local rollback. Use disposable data until compatibility and boundary tests pass.
5. **Evaluate and expand by task family.** Maintain real-device evidence, repeated task results, adversarial cases, costs, and a visible capability matrix. Release unattended support only for workflows demonstrated to fit its operating envelope.

These are proposed work packages, not implementation changes made during this research. Keep domain types and ports in `contracts`, orchestration in `core`, and concrete implementations in adapters/composition, following the repository's dependency rules. Preserve schema validation, path security, append-only audit integrity, selected-model behavior, and production Keychain isolation in tests.

## Primary-source inventory and caveats

All links were accessed for this research. Versioned papers are pinned below; unversioned engineering and documentation pages can change. Empirical claims above were checked against their reported methods, results, or limitations, rather than inferred from titles alone.

| # | Source | Evidence type and relevance |
| --- | --- | --- |
| 1 | [OSWorld 2.0, v2](https://arxiv.org/html/2606.29537v2) | July 2026 benchmark revision; long workflows and final-state scoring. Environment and task distribution differ from this product. |
| 2 | [StateAct, v1](https://arxiv.org/html/2607.22798v1) | July 2026 preprint; hybrid state access, memory, and finish-gate ablations. Not a production containment design. |
| 3 | [CaMeL-NOVA, v3](https://arxiv.org/html/2601.09923v3) | 2026 revised preprint; control-flow separation for computer use and residual branch-steering attacks. |
| 4 | [CaMeL, v2](https://arxiv.org/html/2503.18813v2) | 2025 research; capability and information-flow enforcement. Porting its guarantees to ambiguous GUI actions requires additional work. |
| 5 | [Architecting Security for Agentic Capabilities in Chrome](https://blog.google/security/architecting-security-for-agentic/) | Google engineering account; separate critic, origin restrictions, and implementation-stage caveats. |
| 6 | [How we contain Claude across products](https://www.anthropic.com/research/how-we-contain-claude) | 2026 engineering account and disclosed failure; isolation architecture and limits of domain-based egress. |
| 7 | [Making Claude Code safer with sandboxing](https://www.anthropic.com/research/claude-code-sandboxing) | 2025 coding-product engineering account; OS-enforced boundaries can reduce approval burden. Its reported prompt reduction is not a desktop safety rate. |
| 8 | [Mitigating prompt injections in browser use](https://www.anthropic.com/research/prompt-injection-defenses) | 2025 vendor evaluation; layered defenses and residual adaptive-attack risk. |
| 9 | [Effective harnesses for long-running agents](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents) | 2025 coding-agent engineering account; durable progress and incremental execution. Desktop applicability is an inference. |
| 10 | [Demystifying evals for AI agents](https://www.anthropic.com/research/demystifying-evals-for-ai-agents) | 2026 methodology; outcome grading, repeated trials, and different reliability metrics. |
| 11 | [Agent S3](https://www.simular.ai/articles/agent-s3) | Official system report; GUI agent architecture and rollout selection. Page contains evolving results; no score treated as a current universal ranking. |
| 12 | [UFO2: The Desktop AgentOS](https://www.microsoft.com/en-us/research/publication/ufo2-the-desktop-agentos/) | Microsoft publication page; Windows desktop architecture. Used for architectural description, not quantitative claims. |
| 13 | [Introducing OSWorld-Verified](https://xlang.ai/blog/osworld-verified) | Benchmark-maintainer report; task and evaluator corrections. |
| 14 | [OS-Harm, v1](https://arxiv.org/html/2506.14866v1) | Safety benchmark; benign-task harm and adversarial scenarios. Automated harm graders also have limitations. |
| 15 | [RedTeamCUA, v3](https://arxiv.org/html/2505.21936v3) | Revised research; realistic combined web/OS attacks and attack-point evaluation. |
| 16 | [Agentic Browsers and the Same-Origin Policy](https://agent-security.cs.washington.edu/agentic_browsers_sop.html) | UW research, updated April 2026; demonstrated cross-origin leakage. Findings differ by browser; not every examined browser had a demonstrated full exploit. |
| 17 | [Running macOS in a VM on Apple silicon](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon) | Apple platform documentation; guest setup and save/restore constraints. Compatibility must be tested on supported hardware/OS versions. |
| 18 | [Protecting user data with App Sandbox](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox) | Apple platform documentation; restrictions relevant to assistive automation. |
| 19 | [Playwright auto-waiting](https://playwright.dev/docs/actionability) | Official browser automation documentation; actionability and assertion patterns. Not an AX implementation. |
| 20 | [AWS durable execution: idempotency and retries](https://docs.aws.amazon.com/durable-execution/patterns/best-practices/idempotency/) | Official distributed-workflow documentation; retry and side-effect semantics. No AWS dependency is proposed. |

## Verification limits of this report

The code findings are a static inspection of the stated local-main baseline. Research was online and source-linked. No benchmark was rerun, no production account was exercised, and no on-device checklist item was marked passed. The architecture, work order, and proposed evaluation dataset are recommendations requiring implementation and measurement.
