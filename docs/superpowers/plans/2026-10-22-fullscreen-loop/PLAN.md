# Fullscreen loop correction

Approved scope: investigate and fix the computer-use loop reported after asking Safari
to become fullscreen. Preserve existing edits, safety approvals, model and thinking level.
Do not launch or restart the app.

Observed request: 43837967-81F5-4518-88E8-625F061E8545. Backend stopped at 19:29:09
after 15 dispatched actions. Outbox shows one cmd+ctrl+f at 19:28:13, then three
View-menu / Escape cycles. No repeated fullscreen shortcut was dispatched.

- [x] Inspect backend log, request-scoped IPC events and current implementation.
- [x] Reproduce missing native fullscreen evidence and immediate cycle failure in tests.
- [x] Expose native fullscreen state and condition-based observation; distinguish persistent
      owner context from a new request to repeat an already completed operation.
- [x] Add one bounded fresh-observation/replan opportunity at a cycle, blocking the repeated
      transitions while preserving Escape, existing approvals and hard budgets.
- [x] Run targeted Python/native regression suites and static checks; document limits.

The cycle limit is retained. Unsupported fullscreen metadata remains unknown. Recovery
must neither replay uncertain writes nor classify loop escape as task completion.

Completed verification and runtime limits are in HANDOFF.md. The app was not launched,
restarted or installed. Rebuild/restart is required before an owner-run desktop retest.
