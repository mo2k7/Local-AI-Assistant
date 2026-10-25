# Backend redesign wire contract

This document grows with the verified backend work packages. Existing shell and computer-use
envelopes remain defined in [shell-protocol.md](shell-protocol.md) and
[computer-use-live-protocol.md](computer-use-live-protocol.md).

## P0: backend install protection (A-17 / H2)

The backend advertises `shell.install_protection.v1` in `auth.hello.features`. The app records
the authenticated feature set and clears it on disconnect. It advertises its matching device
capability only when that backend feature is present; otherwise shell commands are unavailable.
The backend refuses chat-shell runs and computer-use shell actions on an older app, before
requesting approval or sending an act. Other computer-use actions are unaffected.

Both `shell.run` and the `shell` object of `computer.act` carry `hard_denied_writes`, computed
by the backend at startup from its install root and the real `.venv` target. This is host
configuration, never a model input or approval-card grant. The list is required, nonempty,
limited to 32 absolute non-root paths of at most 4096 UTF-8 bytes each, without NUL. Invalid or
missing data refuses execution. A changed list replaces the native session and ends its jobs.

All sandboxed command paths, including approved git argv runs, apply these denies after every
grant. Ancestors cannot be renamed or removed to move the protected tree out of its policy.
Ordinary sibling files remain writable. A-24 in `backend-plan/00-architecture.md` explicitly
retains chat sudo as an administrator exception. The agent may request it, but nothing runs
until the owner approves that exact command with owner authentication. Each run also uses
`sudo -k` for fresh macOS Touch ID escalation. The card is high risk, never offers Always Allow,
and discloses that the command runs outside the sandbox and can change the agent's code,
environment and stored data. Mandatory denies still apply to every later sandboxed run;
computer-use `run_shell` continues to refuse sudo.

<!-- example: shell.install_protection.sandbox -->
```json
{
  "allowed_roots": ["/Users/me/Documents"],
  "home": "/Users/me",
  "base_path": "/usr/bin:/bin:/usr/sbin:/sbin",
  "hard_denied_writes": ["/Users/me/Developer/ai-agent", "/Users/me/envs/ai-agent"]
}
```

The existing T0 approval fields carry the administrator scope; there is no new approval path
or model-supplied permission. Missing/failed owner authentication, denial, timeout, disconnect,
an Always response or a replay authorizes nothing. `detail` is the exact, normalized argv
displayed to the owner. The real wire adds the host-minted `approval_id`.

<!-- example: shell.admin_approval -->
```json
{
  "tool": "shell",
  "title": "Run administrator command",
  "detail": "sudo -k /usr/bin/printf 'admin marker'",
  "reasons": [
    "Runs as administrator outside the shell sandbox. Can change the agent's code, environment and stored data.",
    "runs as root (sudo)"
  ],
  "risk": "high",
  "offers_always": false,
  "requires_owner_auth": true
}
```
