# Live computer use: wire protocol

Contract between the Python backend (`agent_host/computer_use/`) and the SwiftUI app
(`ui/AIAgentUI/Services/ComputerUse/Live/`) for the live computer-use redesign
(`docs/superpowers/specs/2026-10-17-live-computer-use-design.md`). Both lanes code against
this file and against the fixtures in `tests/fixtures/computer_use/`:

| Fixture | Message |
|---|---|
| `screen_state_textedit.json` | `computer.screen_state`, `tier: "ax"`, complete element list (no `screenshot_mime`: a PNG, C18) |
| `screen_state_jpeg.json` | `computer.screen_state` as the app sends a full perceive now: `screenshot_mime: "image/jpeg"` (C18) |
| `screen_state_chrome_truncated.json` | `computer.screen_state`, `truncated: true`, contains a secure field |
| `act_result_ok.json` | `computer.act_result`, success, `after` present |
| `act_result_stale.json` | `computer.act_result`, refused by the pre-check (element moved) |
| `screen_state_live_mail.json` | `computer.screen_state` exactly as sent: `perceive_id`, no screenshot, a secure field |
| `perceive_no_image.json` | `perceive` exactly as sent when no screenshot is wanted: `want_image: false` (C17) |
| `act_live.json` | `act` exactly as sent: `expires_at_ms`, `perceive_id`, `expect_role` / `expect_label` |
| `act_result_typed_partial.json` | `computer.act_result`, typing stopped at a Return/Tab, `typed_chars` |
| `act_result_outcome_unknown.json` | `computer.act_result`, `outcome_unknown:` (the app cannot tell whether it happened) |
| `act_result_screen_changed.json` | `computer.act_result`, refused: the app perceived again since the backend's pre-check |
| `act_result_expired.json` | `computer.act_result`, refused: read after `expires_at_ms` |
| `act_run_shell.json` | `act` for `run_shell` exactly as sent: the chat shell's sandbox in `shell` (C19) |
| `act_result_run_shell.json` | `computer.act_result` for `run_shell`: the command's `output` (C19) |

Fixtures are the payload (`params` / lifecycle `payload`) only, never the envelope. The Python model
that parses them is `agent_host/computer_use/screen_state.py`; the session's parsers are
`screen_state_from_payload` and `act_result_from_payload` in `agent_host/computer_use/ports.py`.
`screen_state_textedit.json`, `screen_state_chrome_truncated.json` and `screen_state_jpeg.json` are the
capture payload before the app tags it with `perceive_id` (C11); `screen_state_live_mail.json` is the
message as sent.

This file was amended in Task 14 to match what was built. The rulings that changed the wire are
cited where they apply: empty screenshots (R21/R31), `ui.ask` / `ask_resolved` (R44/R59), the C8
state names (R56), `set_value` (R57), `guard_resolved` decisions (R61), `what_truncated` (R64),
`outcome_unknown:` (R50), `expires_at_ms` (R84), `perceive_id` (R86), `typed_chars` (R92),
`owner_auth` (R100), the `expect_*` pre-check fields (R6/R10/R11), and `act.shell` /
`act_result.output` (S7, C19).

## 1. Transport

Both directions reuse the existing WebSocket JSON-RPC 2.0 channel (newline-delimited JSON).

**Backend to app** is a `SystemMessage` lifecycle event
(`SystemMessage.lifecycle_event(request_id, domain="computer", action=..., payload=...)`). The
envelope `id` is an id the IPC bridge already knows (the in-flight request that started the
session), not the per-operation id; the per-operation correlation id travels as `op_id` inside
`payload`.

<!-- example: envelope.backend_to_app -->
```json
{
  "jsonrpc": "2.0",
  "id": "req-1",
  "type": "system",
  "system": {
    "event": "lifecycle",
    "domain": "computer",
    "action": "perceive",
    "payload": {"op_id": "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c", "max_elements": 400}
  }
}
```

**App to backend** is a JSON-RPC request whose `params` is the payload in the table below. The
app's `IPCClient.sendRPC` also adds a `correlation_id` to `params`; the backend ignores it, and
both sides must ignore unknown keys.

<!-- example: envelope.app_to_backend -->
```json
{
  "jsonrpc": "2.0",
  "id": "5d0b7c34-1f9e-4a52-8a7e-3c6f2b9d1e40",
  "method": "computer.control",
  "params": {"action": "stop", "correlation_id": "e2a4c6b8-0d1f-4352-9a7b-8c6d5e4f3a21"}
}
```

## 2. Messages

Backend → app: `SystemMessage.lifecycle_event(request_id, domain="computer", action=…, payload=…)`.
App → backend: JSON-RPC methods. All carry `op_id` (uuid hex) where a reply is expected.

| Direction | action / method | payload |
|---|---|---|
| B→A | `perceive` | `{op_id, max_elements: 400, want_image?: false}` (`want_image` is sent only when `false`; missing means `true`, C17) |
| A→B | `computer.screen_state` | `{op_id, perceive_id, error?, screenshot_png_b64 (image b64, "" allowed), screenshot_mime?: "image/jpeg"\|"image/png" (missing means png, C18), width_pt, height_pt, scale, app_name, bundle_id, window_title, window_fullscreen?, url, elements: [Element], truncated, tier: "ax"\|"canvas"}` |
| B→A | `act` | `{op_id, action: ActionPayload, expires_at_ms, perceive_id, shell?: {allowed_roots, hard_denied_writes, home, base_path}}` (`shell` only on a `run_shell`, C19) |
| A→B | `computer.act_result` | `{op_id, ok, error, used: "ax"\|"events", precheck: {found, frame, enabled}, after: Element\|null, typed_chars?, output?, shell?}` (`output` and `shell` only for a `run_shell` that reached the shell engine, C19) |
| B→A | `ui` | `{kind, ...}` kinds: `arrow_to{x,y,label}`, `outline{frame,color}`, `step{index,text,status}`, `heard{text,effect}`, `state{state, mode}`, `guard{guard_id, category, action, what, what_truncated, full_what, why, buttons:[...], timeout_s, frame, owner_auth}`, `guard_resolved{guard_id, decision}`, `ask{ask_id, question}`, `ask_resolved{ask_id, reason}`, `done{summary}`, `error{text}` |
| A→B | `computer.control` | `{action: pause\|resume\|stop\|undo\|take_over\|hand_back\|step_go\|step_skip\|set_mode, mode?: "auto"\|"step"}` |
| A→B | `computer.steer` | `{kind: "say"\|"type"\|"point", text?, point?: {x,y}, element_id?, ask_id?}` |
| A→B | `computer.feedback` | `{phase: "begin"\|"submit"\|"cancel", feedback_id, text?, ask_id?}`; owner-bound, acknowledged and idempotent |
| A→B | `tool.confirm` (existing) | `{request_id: guard_id, approved: bool, scope?: "once"\|"task"}` (`scope` defaults to `"once"`) |

`Element = {id:int, role, subrole, label, value (≤200 chars, "" if secure), frame:[x,y,w,h] (screen pts, top-left origin), enabled, focused, selected, secure, text_selection:[loc,len]|null, actions:[str]}`

Optional `ancestry:[str]` contains at most 64 actual AX ancestor roles, root first,
provided by the native traversal. Older clients omit it and are treated as having unknown
provenance. Labels and geometry never establish native provenance. A browser radio tab
under a native `AXWindow`/`AXTabGroup`, outside every `AXWebArea`, can be selected without
treating its page-authored title as a purchase command. Overlapping landing controls,
dialogs, credentials and real purchase activation still receive normal guards.

Backend-only planning actions (`set_plan{steps}`, `remember{key,text}`, `recall{key}`,
`complete_step{step_id,evidence}`) never become an `act` IPC request. Notes are untrusted
data, cannot grant permissions, and completion evidence must be visible now. The task
is retained in full (up to 200000 characters, rejected explicitly above that limit).

The optional `computer_use.scope` request is shown in initial owner approval. Its immutable
host-parsed value bounds research by exact hosts or editing by exact bundle/window title.
A scope never overrides a prior denial, grants high-risk capabilities, or survives a task.
Optional `save_progress: bool` defaults to false. `resume_id` is a 32-character lowercase hex
checkpoint ID and requires `save_progress: true`. Both appear in initial approval. Resume
requires the original task and scope; it restores denials (including nearby point identity),
never grants. An uncertain prior action is not replayed. Outcome `checkpoint_id` is optional.

`ActionPayload = {type, element_id?, x?, y?, text?, mode?, match?, range?, combo?, direction?, amount?, to_element_id?, to_x?, to_y?, name?, title?, url?, command?, ms?, offset?, length?, revision?, expect_role?, expect_label?, expect_to_role?, expect_to_label?}`

Native `read_text` takes `element_id`, UTF-16 `offset` (default 0) and `length` (default 4000,
maximum 8000). `edit_text` takes `element_id`, SHA-256 `revision`, unique exact `match` and
replacement `text`. Nonsecure supported text only; edits use native selected-text replacement.
Optional `act_result.document` is `{text, offset, next_offset, total_utf16, revision, complete}`.
Lengths/revision/completeness are strictly validated. A write readback mismatch is
`outcome_unknown:`, never success. Document text is a bounded untrusted model observation;
it is not automatically written to checkpoints.

Backend-only `observe{expect,timeout_ms}` and `sequence{steps}` are not native IPC actions.
An expectation is a nonempty subset of exact `bundle/window/url/text/role/label` conditions.
Sequence steps contain `action`, `args`, `expect`; 2–5 read/navigation steps only. A semantic
`selector{bundle,window,role,label,ancestors?}` resolves on fresh perception to `element_id`;
the selector never becomes a native command. The ordinary guard, scope, audit and cancellation
path still applies to every step.

## 3. Examples

Each block shows the payload (backend to app) or `params` (app to backend) of one message, minus the
envelope from section 1. The same `op_id` ties a request to its reply.

### `perceive` (backend to app)

<!-- example: perceive -->
```json
{"op_id": "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c", "max_elements": 400}
```

The same request when no screenshot is wanted (C17; `perceive_no_image.json`). The reply is an
ordinary `computer.screen_state` with `screenshot_png_b64: ""` and every other field as usual:

<!-- example: perceive.no_image -->
```json
{"op_id": "9b1d3f5a7c2e4a6c8e0b2d4f6a8c0e2a", "max_elements": 400, "want_image": false}
```

### `computer.screen_state` (app to backend)

The elements below are an excerpt of `screen_state_textedit.json`; the fixture holds the complete
payload. The screenshot is a real image in production (a 1x1 pixel PNG stands in here, and it has no
`screenshot_mime`, so it is a PNG: C18).

<!-- example: computer.screen_state -->
```json
{
  "op_id": "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c",
  "screenshot_png_b64": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==",
  "width_pt": 1440,
  "height_pt": 900,
  "scale": 2.0,
  "app_name": "TextEdit",
  "bundle_id": "com.apple.TextEdit",
  "window_title": "Untitled",
  "url": "",
  "elements": [
    {
      "id": 7,
      "role": "AXTextArea",
      "subrole": "",
      "label": "Text",
      "value": "Meeting notes\nBuy milk\nCall Sam",
      "frame": [320.0, 200.0, 800.0, 520.0],
      "enabled": true,
      "focused": true,
      "selected": false,
      "secure": false,
      "text_selection": [31, 0],
      "actions": []
    },
    {
      "id": 8,
      "role": "AXButton",
      "subrole": "",
      "label": "Share",
      "value": "",
      "frame": [1060.0, 160.0, 48.0, 24.0],
      "enabled": false,
      "focused": false,
      "selected": false,
      "secure": false,
      "text_selection": null,
      "actions": ["AXPress"]
    }
  ],
  "truncated": false,
  "tier": "ax"
}
```

What the app sends for a full perceive now (C18; `screen_state_jpeg.json`): the same message with
`screenshot_mime`, here a real 1x1 pixel JPEG. The elements are the same excerpt of the fixture.

<!-- example: computer.screen_state.jpeg -->
```json
{
  "op_id": "a7c3e1f9b5d24680ace2468bdf13579b",
  "screenshot_png_b64": "/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAABAAEDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBAMDAwQFBAQEBAUHBQUFBQUHCAcHBwcHBwgICAgICAgICgoKCgoKCwsLCwsNDQ0NDQ0NDQ0N/9sAQwECAgIDAwMGAwMGDQkHCQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0NDQ0N/90ABAAB/9oADAMBAAIRAxEAPwDuKKKK/wBAD5c//9k=",
  "screenshot_mime": "image/jpeg",
  "width_pt": 1440,
  "height_pt": 900,
  "scale": 2.0,
  "app_name": "TextEdit",
  "bundle_id": "com.apple.TextEdit",
  "window_title": "Untitled",
  "url": "",
  "elements": [
    {
      "id": 7,
      "role": "AXTextArea",
      "subrole": "",
      "label": "Text",
      "value": "Meeting notes\nBuy milk\nCall Sam",
      "frame": [320.0, 200.0, 800.0, 520.0],
      "enabled": true,
      "focused": true,
      "selected": false,
      "secure": false,
      "text_selection": [31, 0],
      "actions": []
    },
    {
      "id": 8,
      "role": "AXButton",
      "subrole": "",
      "label": "Share",
      "value": "",
      "frame": [1060.0, 160.0, 48.0, 24.0],
      "enabled": false,
      "focused": false,
      "selected": false,
      "secure": false,
      "text_selection": null,
      "actions": ["AXPress"]
    }
  ],
  "truncated": false,
  "tier": "ax"
}
```

When the app cannot perceive (no Screen Recording permission, app hung, ...) it replies with `error`
and nothing else besides `op_id`:

<!-- example: computer.screen_state.error -->
```json
{"op_id": "c0a8e5d27b1f4a3e9d6c2b1a0f9e8d7c", "error": "Screen Recording permission is not granted"}
```

The message exactly as the app sends it (identical to `screen_state_live_mail.json`): tagged with
`perceive_id` (C11), with no screenshot this turn (C15), and a secure field whose value is never read
(C7):

<!-- example: computer.screen_state.live -->
```json
{
  "op_id": "4e6a8c0b2d1f43a5b7c9e1d3f5a7b9c1",
  "perceive_id": 3,
  "screenshot_png_b64": "",
  "width_pt": 1440,
  "height_pt": 900,
  "scale": 2.0,
  "app_name": "Mail",
  "bundle_id": "com.apple.mail",
  "window_title": "New Message",
  "url": "",
  "elements": [
    {
      "id": 1,
      "role": "AXWindow",
      "subrole": "",
      "label": "New Message",
      "value": "",
      "frame": [
        0.0,
        0.0,
        1440.0,
        900.0
      ],
      "enabled": true,
      "focused": false,
      "selected": false,
      "secure": false,
      "text_selection": null,
      "actions": []
    },
    {
      "id": 4,
      "role": "AXTextField",
      "subrole": "",
      "label": "Subject",
      "value": "Dentist",
      "frame": [
        400.0,
        200.0,
        600.0,
        30.0
      ],
      "enabled": true,
      "focused": true,
      "selected": false,
      "secure": false,
      "text_selection": [
        7,
        0
      ],
      "actions": []
    },
    {
      "id": 5,
      "role": "AXTextField",
      "subrole": "AXSecureTextField",
      "label": "Password",
      "value": "",
      "frame": [
        400.0,
        260.0,
        600.0,
        30.0
      ],
      "enabled": true,
      "focused": false,
      "selected": false,
      "secure": true,
      "text_selection": null,
      "actions": []
    },
    {
      "id": 6,
      "role": "AXButton",
      "subrole": "",
      "label": "Send",
      "value": "",
      "frame": [
        840.0,
        520.0,
        80.0,
        40.0
      ],
      "enabled": true,
      "focused": false,
      "selected": false,
      "secure": false,
      "text_selection": null,
      "actions": [
        "AXPress"
      ]
    }
  ],
  "truncated": false,
  "tier": "ax"
}
```

### `act` (backend to app)

<!-- example: act -->
```json
{
  "op_id": "7f3a9c1e2b4d4e58a0c6d1f9b2e3a4c5",
  "action": {
    "type": "type_text",
    "element_id": 7,
    "text": "\nDentist 3pm",
    "mode": "insert",
    "expect_role": "AXTextArea",
    "expect_label": "Text"
  },
  "expires_at_ms": 1792600000000,
  "perceive_id": 1
}
```

`expires_at_ms` (C12) and `perceive_id` (C11) are top-level; the `expect_*` fields (C3) are inside
`action`. The rest of this section shows `action` objects without them.

A `run_shell` act also carries the chat shell's sandbox in `shell` (C19; identical to
`act_run_shell.json`):

<!-- example: act.run_shell -->
```json
{
  "op_id": "3c5e7a9b1d2f4a6c8e0b2d4f6a8c0e2b",
  "action": {
    "type": "run_shell",
    "command": "curl -s https://example.com/status -o /Volumes/Shared/status.html",
    "rights": {
      "network": true,
      "extra_write_paths": ["/Volumes/Shared/status.html"],
      "allow_open": false
    }
  },
  "expires_at_ms": 1792600059000,
  "perceive_id": 4,
  "shell": {
    "allowed_roots": ["/Users/me/proj"],
    "home": "/Users/me",
    "base_path": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    "hard_denied_writes": ["/Users/me/Developer/ai-agent", "/Users/me/Developer/ai-agent/.venv"]
  }
}
```

More `action` objects, one per action `type` (field meanings are in C3):

<!-- example: act.actions -->
```json
[
  {"type": "click", "element_id": 6, "expect_role": "AXRadioButton", "expect_label": "Align Left"},
  {"type": "click", "x": 640.0, "y": 380.0},
  {
    "type": "double_click",
    "element_id": 6,
    "expect_role": "AXRadioButton",
    "expect_label": "Align Left"
  },
  {
    "type": "right_click",
    "element_id": 6,
    "expect_role": "AXRadioButton",
    "expect_label": "Align Left"
  },
  {
    "type": "type_text",
    "element_id": 7,
    "expect_role": "AXTextArea",
    "expect_label": "Text",
    "text": "Hello",
    "mode": "replace_all"
  },
  {
    "type": "select_text",
    "element_id": 7,
    "expect_role": "AXTextArea",
    "expect_label": "Text",
    "match": "Buy milk"
  },
  {
    "type": "select_text",
    "element_id": 7,
    "expect_role": "AXTextArea",
    "expect_label": "Text",
    "range": [14, 8]
  },
  {"type": "key", "combo": "cmd+shift+4"},
  {
    "type": "scroll",
    "element_id": 7,
    "expect_role": "AXTextArea",
    "expect_label": "Text",
    "direction": "down",
    "amount": 5
  },
  {
    "type": "drag",
    "element_id": 6,
    "expect_role": "AXRadioButton",
    "expect_label": "Align Left",
    "to_element_id": 9
  },
  {"type": "drag", "x": 100.0, "y": 200.0, "to_x": 300.0, "to_y": 200.0},
  {"type": "open_app", "name": "Notes"},
  {"type": "focus_window", "name": "Google Chrome", "title": "Inbox"},
  {"type": "navigate", "url": "https://example.com/"},
  {"type": "run_shell", "command": "ls -la ~/Desktop"},
  {"type": "wait", "ms": 1500}
]
```

`set_value` (R57) is sent only by the backend's undo, to restore a field's exact previous text:

<!-- example: act.set_value -->
```json
{"type": "set_value", "element_id": 7, "text": "Meeting notes\nBuy milk\nCall Sam", "expect_role": "AXTextArea", "expect_label": "Text"}
```

### `computer.act_result` (app to backend)

Success (identical to `act_result_ok.json`; it answers the `act` example above):

<!-- example: computer.act_result.ok -->
```json
{
  "op_id": "7f3a9c1e2b4d4e58a0c6d1f9b2e3a4c5",
  "ok": true,
  "error": "",
  "used": "ax",
  "precheck": {"found": true, "frame": [320.0, 200.0, 800.0, 520.0], "enabled": true},
  "after": {
    "id": 7,
    "role": "AXTextArea",
    "subrole": "",
    "label": "Text",
    "value": "Meeting notes\nBuy milk\nCall Sam\nDentist 3pm",
    "frame": [320.0, 200.0, 800.0, 520.0],
    "enabled": true,
    "focused": true,
    "selected": false,
    "secure": false,
    "text_selection": [43, 0],
    "actions": []
  }
}
```

Refused by the pre-check because the element is no longer where the last `screen_state` put it
(identical to `act_result_stale.json`; nothing was performed):

<!-- example: computer.act_result.stale -->
```json
{
  "op_id": "9b2d4f6a8c0e4a1b93d5f7a9c1e3b5d7",
  "ok": false,
  "error": "Element 7 is no longer where it was when the screen was read (it moved); nothing was done. Re-read the screen before acting.",
  "used": "ax",
  "precheck": {"found": true, "frame": [320.0, 260.0, 800.0, 460.0], "enabled": true},
  "after": null
}
```

Typing stopped at a Return or Tab in a single-line field (C13; `act_result_typed_partial.json`):

<!-- example: computer.act_result.typed_partial -->
```json
{
  "op_id": "9b2d4f6a8c0e4a1b93d5f7a9c1e3b5d7",
  "ok": false,
  "error": "stopped at Return/Tab after 5 characters — the rest was not typed",
  "used": "events",
  "precheck": {
    "found": true,
    "frame": [
      400.0,
      200.0,
      600.0,
      30.0
    ],
    "enabled": true
  },
  "after": null,
  "typed_chars": 5
}
```

The app cannot tell whether the action happened (C1; `act_result_outcome_unknown.json`):

<!-- example: computer.act_result.outcome_unknown -->
```json
{
  "op_id": "9b2d4f6a8c0e4a1b93d5f7a9c1e3b5d7",
  "ok": false,
  "error": "outcome_unknown: the app stopped answering during the click; it may or may not have happened",
  "used": "events",
  "precheck": {
    "found": true,
    "frame": [
      840.0,
      520.0,
      80.0,
      40.0
    ],
    "enabled": true
  },
  "after": null
}
```

Refused because the app perceived again after the backend's pre-check (C11;
`act_result_screen_changed.json`):

<!-- example: computer.act_result.screen_changed -->
```json
{
  "op_id": "9b2d4f6a8c0e4a1b93d5f7a9c1e3b5d7",
  "ok": false,
  "error": "screen changed since this action was planned (perceive 3, now 4); nothing was done",
  "used": "ax",
  "precheck": {
    "found": true,
    "frame": null,
    "enabled": true
  },
  "after": null
}
```

A `run_shell` that ran carries its `output` (C19; identical to `act_result_run_shell.json`; the
app's one redaction pass already masked the key):

<!-- example: computer.act_result.run_shell -->
```json
{
  "op_id": "3c5e7a9b1d2f4a6c8e0b2d4f6a8c0e2b",
  "ok": true,
  "error": "",
  "used": "ax",
  "precheck": {"found": true, "frame": null, "enabled": true},
  "after": null,
  "output": "status: ok\nOPENAI_API_KEY=[REDACTED:openai_api_key]\n",
  "shell": {
    "cwd": "/Users/me/proj",
    "exit_code": 0,
    "signal": null,
    "duration_ms": 412,
    "truncated_bytes": 0,
    "timed_out": false,
    "stopped": false,
    "ran": true,
    "git_quarantined": 0
  }
}
```

Refused because the app read the act after its `expires_at_ms` (C12; `act_result_expired.json`):

<!-- example: computer.act_result.expired -->
```json
{
  "op_id": "9b2d4f6a8c0e4a1b93d5f7a9c1e3b5d7",
  "ok": false,
  "error": "expired — nothing was done",
  "used": "ax",
  "precheck": {
    "found": true,
    "frame": null,
    "enabled": true
  },
  "after": null
}
```

### `ui` (backend to app)

One example per `kind`. The spellings of the enumerated values are fixed by C8.

<!-- example: ui.arrow_to -->
```json
{"kind": "arrow_to", "x": 1084.0, "y": 172.0, "label": "Share"}
```

<!-- example: ui.outline -->
```json
{"kind": "outline", "frame": [1060.0, 160.0, 48.0, 24.0], "color": "purple"}
```

<!-- example: ui.step -->
```json
{"kind": "step", "index": 3, "text": "Typing the reminder into the document", "status": "acting"}
```

<!-- example: ui.heard -->
```json
{"kind": "heard", "text": "make it bold instead", "effect": "Adjusted plan"}
```

<!-- example: ui.state -->
```json
{"kind": "state", "state": "running", "mode": "auto"}
```

<!-- example: ui.guard -->
```json
{
  "kind": "guard",
  "guard_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12",
  "category": "send_submit",
  "action": "click",
  "what": "Click \"Send\" in Mail",
  "what_truncated": false,
  "full_what": "Click \"Send\" in Mail",
  "why": "Submitting or sending can't be undone from here",
  "buttons": [
    "deny",
    "show_first",
    "once",
    "task"
  ],
  "timeout_s": 60,
  "frame": [
    840.0,
    520.0,
    80.0,
    40.0
  ],
  "owner_auth": false
}
```

A high-risk card (`owner_auth: true`, C9): the app asks for Touch ID or the login password before
"Allow once" takes effect. A shell card is never shortened and its `full_what` is the exact command
(R55b, R64). A `run_shell` card also carries `command` (R109, C9), the exact string the `act` will
carry, and `shell_rights` (R75, C19), the sandbox rights the act will carry; the app's shell latch
approves exactly that command with exactly those rights:

<!-- example: ui.guard.shell -->
```json
{
  "kind": "guard",
  "guard_id": "8e0a2c4e6f8143a5b7d9f1a3c5e7b9d0",
  "category": "shell",
  "action": "run_shell",
  "what": "Run shell command: ls -la ~/Desktop",
  "what_truncated": false,
  "full_what": "ls -la ~/Desktop",
  "why": "A shell command can change or delete anything on this Mac",
  "buttons": [
    "deny",
    "show_first",
    "once"
  ],
  "timeout_s": 60,
  "frame": [
    400.0,
    200.0,
    600.0,
    30.0
  ],
  "owner_auth": true,
  "command": "ls -la ~/Desktop",
  "shell_rights": {"network": false, "extra_write_paths": [], "allow_open": false}
}
```

<!-- example: ui.guard_resolved -->
```json
{"kind": "guard_resolved", "guard_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12", "decision": "once"}
```

<!-- example: ui.ask -->
```json
{"kind": "ask", "ask_id": "6b8d0f2a4c6e48a1b3d5f7091a2b3c4d", "question": "Which colour should the heading be?"}
```

<!-- example: ui.ask_resolved -->
```json
{"kind": "ask_resolved", "ask_id": "6b8d0f2a4c6e48a1b3d5f7091a2b3c4d", "reason": "answered"}
```

<!-- example: ui.done -->
```json
{"kind": "done", "summary": "Added \"Dentist 3pm\" to the TextEdit note"}
```

<!-- example: ui.error -->
```json
{"kind": "error", "text": "Could not read the screen after 2 attempts"}
```

### `computer.control` (app to backend)

<!-- example: computer.control.stop -->
```json
{"action": "stop"}
```

<!-- example: computer.control.set_mode -->
```json
{"action": "set_mode", "mode": "step"}
```

### `computer.steer` (app to backend)

<!-- example: computer.steer.say -->
```json
{"kind": "say", "text": "use the blue one instead"}
```

<!-- example: computer.steer.type -->
```json
{"kind": "type", "text": "also cc Sam"}
```

<!-- example: computer.steer.point -->
```json
{"kind": "point", "point": {"x": 912.0, "y": 304.0}, "element_id": 12}
```

An answer to the open `ui.ask` question carries its `ask_id` (C14):

<!-- example: computer.steer.answer -->
```json
{"kind": "type", "text": "dark blue", "ask_id": "6b8d0f2a4c6e48a1b3d5f7091a2b3c4d"}
```

### `tool.confirm` (app to backend, existing method)

"Allow once":

<!-- example: tool.confirm.once -->
```json
{"request_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12", "approved": true, "scope": "once"}
```

"Allow for this task":

<!-- example: tool.confirm.task -->
```json
{"request_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12", "approved": true, "scope": "task"}
```

"Deny" (`scope` omitted, which means `"once"` and is irrelevant for a denial):

<!-- example: tool.confirm.deny -->
```json
{"request_id": "3c1f5a7b9d2e4f60a8b1c3d5e7f90a12", "approved": false}
```

## 4. Clarifications

The table in section 2 is the contract. The points below only fix what its field names leave open,
so that the two lanes cannot drift. A change to any of them is a change to this file first.

**C1. Errors and `op_id`.** A reply carries the `op_id` of the request it answers. In
`computer.screen_state`, `error` is optional; when it is a non-empty string the app could not perceive,
every other field may be missing, and the backend treats the whole message as a failed perception
(`parse_screen_state` raises `ValueError` carrying the app's text), except an `owner_hold:` error,
which is an interruption (below). In `computer.act_result`, `error`
is always present: `""` when `ok` is true, otherwise one human-readable sentence that the backend may
show to the model. Code must not parse it, except for four machine-readable prefixes:

| `error` starts with | Meaning | Backend |
|---|---|---|
| `outcome_unknown:` | The app cannot tell whether the action happened (R50) | Treated like an act timeout: never retried, the model is told to re-check the screen |
| `screen changed since this action was planned` | The app perceived again after the backend's pre-check (R86, C11) | Nothing was done; re-perceive and re-plan |
| `expired — nothing was done` | The act was read after `expires_at_ms` (R84, C12) | Nothing was done; reported as a failed step, never retried |
| `owner_hold:` | The owner paused or took over (R110). On an `act`: it was cancelled or refused by the hold and may have partly happened. On a `screen_state` `error`: the perceive was cancelled or refused by the hold | An interruption, not a failure: an act is treated like `outcome_unknown:` (never retried); a perceive is never a perception failure. The backend waits for the hand-back, then looks again |

**C2. Pre-check.** `precheck` describes the target element as the app found it just before acting:
`found` (it still resolves), `frame` (its current `[x, y, w, h]`, or `null` when `found` is false or
the action has no element target) and `enabled`. A request refused by the pre-check has `ok: false`,
`after: null`, and nothing was performed; `used` then names the mechanism that would have been used.
The pre-check also compares the resolved element's `role` and
`label` with the action's `expect_role` and `expect_label` (C3); if either differs, the id now points
at something else, so the app reports `found: false`, `ok: false`, `after: null` and executes nothing.
The backend treats an element as stale when `found` is false or `frame` has moved away from the frame
in the last `screen_state`, and then re-perceives and re-plans instead of acting. An action with no
element target (`key`, `open_app`, a click by coordinates, ...) reports
`{"found": true, "frame": null, "enabled": true}`.

**C3. `ActionPayload`.** `type` is the action name (`click`, `double_click`, `right_click`, `type_text`,
`select_text`, `key`, `scroll`, `drag`, `open_app`, `focus_window`, `navigate`, `run_shell`, `wait`).
`ask_user` and `done` are handled inside the backend and are never sent. `intent` is not part of the
payload (the app learns it from the `ui` `step` message). Only the fields an action needs are present,
except that every action with an `element_id` also carries `expect_role` and `expect_label`.
`set_value` (R57) is sent only by the backend's undo: it sets `text` as the element's whole value
through AX, never by typing.

**Element ids are assigned per perceive**, in traversal order, and are **not stable across
perceives**: the same id in a later `screen_state` may be a different element. An `act` may only
target an id taken from the most recent `screen_state` the app sent, and says which element it
means through `expect_role` and `expect_label`, copied from that element. Likewise every
`to_element_id` carries `expect_to_role` and `expect_to_label` (R6/R10/R11). The app's pre-check
refuses the act (nothing is done) when the element it resolves no longer has that role and label.

| Field | Meaning |
|---|---|
| `element_id` | Target element; resolved by the app against the most recent `screen_state` it sent |
| `expect_role`, `expect_label` | The `role` and `label` of the `element_id` element in that `screen_state`; the app refuses the action (C2) if the resolved element's role or label differ. Present exactly when `element_id` is |
| `x`, `y` | Target point, screen points, top-left origin (fallback when no element fits) |
| `text` | `type_text`: the text to type (at most 10 000 UTF-16 units; no control characters except tab, newline and return, and no U+0085, U+2028, U+2029 (R66, R92)). `set_value`: the whole new value |
| `mode` | `type_text`: `insert`, `replace_selection` or `replace_all` |
| `match` | `select_text`: select the first occurrence of this literal string in the element's value |
| `range` | `select_text`: `[location, length]` in UTF-16 code units of the element's value |
| `combo` | `key`: lowercase modifiers and one key joined by `+`, e.g. `cmd+shift+4`, `return`, `escape` |
| `direction`, `amount` | `scroll`: `up`, `down`, `left` or `right`; number of scroll steps (integer) |
| `to_element_id`, `to_x`, `to_y` | `drag`: destination (element or point) |
| `name`, `title` | `open_app`: app name. `focus_window`: app name and window title |
| `url` | `navigate`: http or https URL with a host |
| `command` | `run_shell`: the exact command line |
| `rights` | `run_shell`: `{network, extra_write_paths, allow_open, git_argv?}`, the sandbox rights this run gets beyond the default profile (C19, R75); `git_argv` (R77f) only for a plain `git init`/`git clone`, which the app then runs as that argv without a shell; missing means none |
| `ms` | `wait`: milliseconds |
| `expect_to_role`, `expect_to_label` | Pre-check: the role and label `to_element_id` must still have |

**C4. `after`.** The target element re-read after acting, as a full `Element`. `null` when the action
has no element target or when `ok` is false.

**C5. Geometry.** All frames and points are screen points (not pixels) with the origin at the top-left
of the primary display. `scale` is the display's backing scale. Consumers must not assume the image's
pixel size is points x `scale` (C18 caps it at 1440 px on the long edge); use `width_pt`, `height_pt`
and the image's own size.

**C6. Text offsets.** `text_selection` and `range` are `[location, length]` in UTF-16 code units of
the element's `value` (the unit of `AXSelectedTextRange`), not Python code points.

**C7. Secure fields.** An element is secure when its role or subrole is `AXSecureTextField`. Its
`value` is never read by the app and is always `""` on the wire; the backend also discards any value
it receives for a secure element and shows the model `••••`.

**C8. `ui` vocabulary.**

| Field | Values |
|---|---|
| `step.status` | `planning`, `proposed`, `acting`, `done`, `failed`, `skipped` |
| `state.state` | `running`, `paused`, `awaiting_step`, `awaiting_guard`, `taken_over`, `stopped` |
| `state.mode` | `auto`, `step` |
| `outline.color` | `purple` (agent target), `red` (guard) |
| `guard.category` | `delete`, `send_submit`, `purchase`, `shell`, `settings`, `discard_unsaved`, `permission`, `credential`, `unknown` |
| `guard.buttons` | any of `deny`, `show_first`, `once`, `task`, in display order; `task` is absent when "Allow for this task" is not permitted (`shell`, `purchase`, `credential`, `delete`; any target that is a container (R97); and any card where the click lands on another element than the one named (R105/R105b)) |
| `guard.shell_rights` | `run_shell` cards only: the `rights` the act will carry (C19, R75); the app shows them and latches them with `command` |
| `guard.owner_auth` | `true` for `shell`, `credential`, `purchase`, `delete`, `permission`, `settings`, `unknown` (R100); `false` otherwise |
| `guard_resolved.decision` | `once`, `task`, `deny`, `timeout`, `cancelled` (R61) |
| `ask_resolved.reason` | `answered`, `timeout`, `cancelled` (R59) |

The app shows an unknown value of any of these verbatim rather than failing. `heard.effect` is display
text, e.g. `Adjusted plan`. `step.index` counts from 1. `guard.timeout_s` is 60. `state.state` uses
only the six C8 values (R56); the backend always ends a session with `state: "stopped"`.
`guard.what` may be shortened for display; `what_truncated` says so and `full_what` is never
shortened (R64). Shell and credential cards are never shortened, and a shell card's `full_what` is
the exact command (R55b).

**C9. Guard round trip.** The backend sends `ui` `guard`; its `guard_id` is the `request_id` of the
`tool.confirm` that answers it. A click maps to `tool.confirm` as follows: `deny` is `approved: false`;
`once` is `approved: true, scope: "once"`; `task` is `approved: true, scope: "task"`. `show_first` is
local to the app (it only emphasises the target): it sends nothing and does not resolve the guard. The
backend owns the timer: if no `tool.confirm` arrives within `timeout_s` it denies and emits
`guard_resolved` with `decision: "timeout"`. A stop, take-over, pause or undo abandons the card with
`decision: "cancelled"`. The backend rejects `scope: "task"` for a guard that did not offer `task`.
A decision never comes from voice. When `owner_auth` is `true` (R100) the app requires Touch ID or the
login password before it sends an approving `tool.confirm`; the app treats the union of this flag and
its own list as authoritative (fail closed).

`action` (R109) is the planned action's name (`run_shell`, `click`, `type_text`, ...) on every
card, so the app decides what kind of card it is from `action`, never from `what`.
`command` (R109) is present only on a card whose `action` is `run_shell` and holds the exact command string
the `act` will carry. The app latches only `command` for that act (never `what` / `full_what`, which
are display text); a SHELL card without a string `command` cannot be approved, and SHELL-category
cards for other actions (typing into a terminal, a launcher) never fill the latch.

**C10. Perception limits.** The backend asks for `max_elements: 400`. The app returns visible elements
only, to depth 25, spending at most 0.25 s on any single AX call, and sets `truncated: true` when any
cap cut the list. `value` is at most 200 characters. `tier` is `"ax"` when the app exposed an
accessibility tree and `"canvas"` when it did not (then `elements` may be empty and the model works
from the screenshot and coordinates).

**C11. `perceive_id` (R86).** The app numbers its perceives and tags every `computer.screen_state`
with `perceive_id` (a non-negative integer); a state without one is unusable and the backend treats
it as a perception error. Every `act` carries the `perceive_id` of the state the backend's pre-check
used. If the app has perceived again since then, it refuses the act with the `screen changed since
this action was planned` prefix (C1) and does nothing.

**C12. `expires_at_ms` (R84).** Every `act` carries `expires_at_ms`: unix epoch milliseconds,
`max(act_timeout, 3 s) − 1 s` after it was sent (15 s − 1 s by default; a `run_shell` act uses the
shell act timeout, 60 s − 1 s, R111), so it always expires before the backend stops waiting. The app
kills a shell command's process group when its act expires, so a command never outlives its act. The app refuses an act it reads after that (or whose `expires_at_ms` is missing or not a
number) with `expired — nothing was done`, and stops a long act (typing, a drag) between steps once
it expires.

**C13. `typed_chars` (R92).** A `type_text` that stops part-way replies `ok: false` with
`typed_chars`: the number of UTF-16 code units of `text` actually entered, Return/Tab terminators
included (`\r\n` counts as 2). In a single-line field typing stops at the first Return or Tab with
`stopped at Return/Tab after N characters — the rest was not typed`. Every partial reply carries
`typed_chars`. The backend never retypes: it records exactly that prefix as typed (undo and history)
and re-plans on a fresh perceive. `typed_chars` is absent when nothing was typed.

**C14. `ask_user` round trip (R44, R59).** The backend shows a question with `ui.ask{ask_id,
question}`. Any `computer.steer` with text answers it; one carrying a different `ask_id` is a late
answer and is dropped (audited, never shown to the model). The backend always closes the question
with `ui.ask_resolved{ask_id, reason}`, whatever ended it.

**C15. No screenshot (R21, R31).** `screenshot_png_b64` may be `""` (no Screen Recording permission,
or redaction failed closed). The model then works from the element list only, and coordinates
(`x`/`y`, `to_x`/`to_y`) are refused for that turn.

**C16. Steering fields.** `kind` is `say` (push-to-talk transcript), `type` (typed steer) or `point`.
`text` is the message. A `point` steer carries `point: {x, y}` in screen points (C5) and, when the app
resolved one, the `element_id` under it; the next model turn is told what the owner pointed at.
`ask_id` is set only on an answer to an open `ui.ask` (C14).

**C17. `want_image` (A2).** `perceive` may carry `want_image: false`. The app then skips the screenshot
capture, the mark annotation and the image/base64 encoding, and replies with `screenshot_png_b64: ""`
(a legal state, C15). It still runs the secure-field scan and builds the element map, takes the same
`perceive_id` (C11) and reports the same app, window title, URL, fullscreen state, elements and secure
flags as a full perceive would: only the pixels are missing. A missing `want_image` means `true`, and
only a JSON `false` turns the image off (a full perceive is the default and the safe reading). The backend sends it
only where nothing reads the image: the pre-action check (it compares app, exact window title, host,
targets and the guard verdict, all from elements), `observe` polls (an expectation reads elements,
never pixels), the settle re-read (A5), a `complete_step` note's evidence check when an action
follows in the same reply (A4), and the post-check of a `sequence` routine step that has more steps
queued after it (A12: that screen is checked only against the step's expectation and the next step's
own fresh pre-check, and the next step runs without a model call; a late effect its settle re-read
finds is not re-read in full either). The last step's post-check is a full perceive, and when a
routine stops early (an unmet expectation, a failed or refused step, a changed app or window, an
approval boundary, owner input) the backend takes one full perceive before the model plans. An action with no screen target (`open_app`, `navigate`, `wait`,
`run_shell`, `focus_window`) that follows such a note looks once more, text only, so it is stamped
with the app's latest `perceive_id` (C11), and is sent only if the app, window title and host are
still the ones it was planned on and the guard verdict and scope decision on that look are the ones
it was decided on. The model plans on a full perceive, except a `read_text` continuation screen
(it reuses the pre-check's image-less one and continues the read from the element list): an `observe`
ends on one, and a pre-check that refuses to act is followed by exactly one full perceive before the
model re-plans. Each routine step's pre-check is still a fresh, image-less perceive with the exact
window title. `done`'s final look is image-less too (A12): its evidence check reads element labels
and values, the window title and the URL, and the screen fingerprint excludes pixels. Only when the
evidence is not in that text and the screen is still the one `done` was planned on (the "visual"
fallback, which also requires the final screen to carry a screenshot) does the backend take one full
perceive, and that perceive decides, exactly as the single full look did before. The pre-check still looks at the screen afresh before every act; only its capture is
cheaper. `image_omitted` is not a wire field: the backend marks such a state locally (it asked for
no image), so the model is told "no new screenshot, the screen was re-read as text only" and not the
privacy wording of C15, which stays for an image the app itself withheld. The app can never set it.

**C18. Image format and true scale (A3).** `screenshot_png_b64` keeps its name for compatibility but
holds the image b64, in the format `screenshot_mime` names: `"image/jpeg"` (what the app sends now:
JPEG quality 0.8) or `"image/png"`. The app sends `screenshot_mime` whenever the image is non-empty;
missing means `image/png` (a client that predates this field, and the older fixtures), and any other
value is a malformed payload (the backend rejects it, never guesses). Redaction of secure fields and
the mark annotation are drawn first; the encode is last, so no pixel of a redacted field is in the
encoded image. The live capture is rendered at most 1440 px on its long edge (never above the
display's backing scale), so the image is generally NOT `scale` x the screen in points: a 1440 px
image of a 1470 pt screen is x 0.98. The backend therefore checks the bytes against the mime type
before the model sees them (PNG signature, or JPEG `ff d8 ff`), reads the image's real pixel size
from the PNG IHDR or the JPEG frame header (SOF0, SOF2 or any other SOFn; C4, C8 and CC are not
frame headers), and tells the model `Screenshot is {w_px} x {h_px}
pixels for {w_pt} x {h_pt} points (pixels = points x {w_px / w_pt:.3g}). Give x/y in points.` It sends
the image with the matching `mime_type`. An image that is not base64, does not match its mime type,
or has no readable size is dropped for that turn when it is perceived (never a failed turn or
session): the backend marks the state `image_unreadable` locally (not a wire field), the model plans
from the element list and is told the image could not be read (not the C15 privacy wording), and
x/y replies and `done`'s visual fallback are refused as on any turn without an image. With no image
the header says only `Screen is {w_pt} x {h_pt} points.` An invalid reply, or a `done` the backend
refuses, on such a state is followed by a fresh capture before the model plans again (Ruling 61), and
the backend forgets its last decoded screenshot when the session ends.

**C19. `run_shell` in the sandboxed shell, its rights and its output (S7, R75).** A `run_shell` act carries
`shell: {allowed_roots, hard_denied_writes, home, base_path}`: the chat shell's own sandbox configuration, the values a
chat `shell.run` carries (docs/shell-protocol.md §2.1). The app runs the command in the
computer-use session's own `ShellSession` (the chat shell's engine: a fresh `bash` under the same
`sandbox-exec` profile, writes only inside `allowed_roots`, no network, the same command checks),
created on the session's first `run_shell` and keyed by that session; its `cd` and exported
variables carry over to the next `run_shell` of the same task, and it is terminated (its process
groups and any job killed) when the session ends (done, error, Stop, the kill switch, a disconnect).
An act without a valid `shell` is refused and runs nothing. Nothing else changes: the SHELL guard
card, Touch ID on every command (`owner_auth`), the exact-bytes approval latch and the 60 s cap (or
the act's expiry, whichever is first, C12) all still apply, and the latch is checked first.

*Rights (R75).* Computer use loses nothing the owner could approve in chat: before the card, the
backend classifies the command with the chat shell's classifier, from the shell's current folder
(`act_result.shell.cwd` of the previous run; home at first). Network access, writes to exact
paths outside the allowed roots (its outside writes plus the protected `.git` paths a
repository-creating or config-writing git command needs, Rulings 48/57/60/60c/67) and
LaunchServices for `open` become the action's `rights` `{network, extra_write_paths,
allow_open}`. The SHELL card shows them as `shell_rights` (one line each: "Needs: network
access", "Writes outside allowed folders (one path per line):" followed by each path verbatim on
its own line, never joined, "Opens apps or files (open)"), and the
owner's Touch ID approval latches the command bytes together with exactly that rights set: an
act whose `rights` differ in any way (a flag, a path, their order) finds no approval and is
refused. A run with any right is an elevated run for that one command (R28: the fixed base
environment and the validated cwd, never the carried exports); the app validates each path as
it does for a chat run (no symlink in a writable component, never into a protected folder) and
refuses the run otherwise. The card shows exactly what the latch authorises (R75b): at most 8
paths, each absolute, at most 512 bytes and 2 KB in all, with no control, format, bidi, invisible
or separator character, no tab or newline and no path component starting with a combining mark;
the backend refuses a larger or unsafe set before any card (the app refuses it too), the rights
sit inside the card's scrolled details after the command, and Allow arms only once those details
have been seen to their end (a shortened line keeps Allow disabled). The app shows the rights
in their own section, "Rights for this run", below a divider after the command (never part of
the command text); details that fit count as read, a relayout that makes them scrollable needs
reading again, and a real wheel/trackpad scroll or a scrolling key (Page Down, space, arrows,
End) counts, while a zero-delta gesture-end event is ignored. A `run_shell` approval covers one
run: the app never offers or accepts "Allow for this task" on a shell card (R77). A command that needs nothing extra sends `rights` with every flag
off and runs in the default sandbox. What the chat shell refuses (interactive, full-screen,
password or app-control commands) is refused before any card, with guidance for the model; so is
`sudo`, which has no computer-use path; so is a command that may run a program through
archive or sync options (tar `--to-command`/`-I`/`--checkpoint-action`/…, rsync `-e`/`--rsh`/
`--rsync-path`, zip `-TT`/`--unzip-command`, any unambiguous prefix of those, or an option the
classifier doesn't know, R77b/R77d); and a command the classifier fails on is never run. A
missing `rights` (an older backend) means none.

*Repositories (R77f).* Only one kind of run may create a `.git`: a single plain `git init
[-q] [-b <branch>] <dir>` or `git clone [-q] [-b <branch>] [--depth <n>] [--single-branch]
[-o <name>] <https-url or local repository inside the allowed folders> <dir>`, with nothing else
in the command. Its rights carry `git_argv` (destination and local source absolute), which the
card lists one argument per line under "Creates a repository, running git without a shell" and
the latch binds with the command. The app runs it as argv under `sandbox-exec` with forced
hardening (no hooks path, no fsmonitor, only https and in-root file transport, `--template=`,
no submodule recursion), refuses it if the clone destination exists or the init `.git` exists,
lets only that run create the `.git` entry (as a directory) and fill it, and afterwards checks the
entry is a real directory inside the destination (moving it aside otherwise). Any other command
that would create a repository gets no `.git` grant, and computer use refuses it with the form
to use. A run that holds a write grant outside the allowed folders is never a background job. An
existing repository's config is written the same way (R77g): only a single git command with a
safe setting gets it, as `git_argv`, and computer use refuses any other command that needs it
(a compound such as `git config … && sh x.sh`, an unsafe key such as `core.fsmonitor`, or an
`ext::`/`fd::` remote, or any option outside the subcommand's exact table, R77h). ssh, scp and sftp
`-o` keys are an allowlist (Port, User, ConnectTimeout, BatchMode, StrictHostKeyChecking,
Compression, ServerAlive*, LogLevel, ConnectionAttempts); any other key is treated as running a
program and refused (R77h). Their short options are per-program allowlists too (R77i): any other
letter (scp/sftp `-D`, sftp `-b`/`-s`, `-F`, `-S`, `-I`, `-J`, `-E`, `-O`, …) or any long option is
refused, and rsync's `-e`/`--rsh` must be exactly the word `ssh` or `/usr/bin/ssh` (never a path
resolved at classification time) followed only by allowlisted ssh options and their values, as plain
words separated by single spaces (no quotes, backslashes, tabs, newlines, `--` or positional words).

*Result report.* `computer.act_result.shell` `{cwd, exit_code, signal, duration_ms,
truncated_bytes, timed_out, stopped, ran, git_quarantined}` says how a run that reached the shell
engine ended (absent otherwise); `ran` is false when the engine refused it before spawning anything
(a missing `ran` means true); `git_quarantined` counts new `.git` folders the app moved aside
after the run (R77e: not a real directory inside its repository, a hook other than git's
`*.sample` files, or a config key that runs a program), which also makes the act `ok: false`
with that notice. After an act whose outcome is unknown the backend no longer knows
the shell's folder: until a report arrives, a command whose rights depend on the folder
(relative paths outside the allowed folders) is refused with a hint to use absolute paths. After every `run_shell` act the backend writes a `computer_shell_result` audit
record: the outcome, exit status or signal, duration, output byte count and a truncated flag,
with the command only under `text` (hashed unless the owner opted in); never the output.

`computer.act_result.output` is the run's model text, `ShellRunResult.modelOutput`: one redaction
pass over the raw output (Ruling 62h), never the live drawer stream. It is present whenever the
command ran (`ok: false` too: a non-zero exit, a timeout, a prompt), and absent for any other action
and for a `run_shell` refused before it ran. A missing `output` (an older app) is `""`; a
non-string one is a malformed payload. The backend treats it as untrusted: it runs the shell tool's
model-text pipeline over it again (strip controls, then redact; docs/shell-protocol.md §3.2.1),
then caps it at 4000 characters, keeping the head and the tail around an explicit
`…[N chars omitted]…` marker, and only then puts it in the step's history entry, labelled as
untrusted data (the latest command's output in full, older ones cut like any note). Without the
redactor, or if redaction fails, the model is told the output was withheld. The output is
never written to the audit log; the act's audit record is unchanged (written before the act, with
the command only under `text`, hashed unless the owner opted in).


## Acknowledged correction flow (2026-10-22)

The native correction field sends `computer.feedback` with an owner-generated ID.
`begin` immediately holds new native actions, interrupts stale planning, invalidates
queued routines and holds the backend. It does not close a pending `ask_user` question.
`submit` accepts exactly one bounded owner-authored text, releases only the correction
hold, observes again and replans. `cancel` releases only that correction hold. Explicit
Pause, Take over and Stop remain authoritative.

Responses are `editing`, `accepted` or `cancelled`. Repeating an identical completed
phase/text/question tuple returns the same acknowledgement. Reusing its ID for a different
transaction is rejected. A correction's full transaction (including question ID or cancel
phase) is retained until the native client receives the acknowledgement. Unknown transport
or internal-server failures retain it for exact retry; only `invalid_request` proves a
rejection before acceptance. Draft input requires the existing real-owner event provenance.

`ui.feedback {feedback_id, status}` announces `editing`, `accepted`, `cancelled` or
`applied`; `applied` means a fresh validated plan incorporated the feedback, not that the
task finished. Native `local_ack` is a local reducer field and is never sent by the backend.
The visible state `editing_feedback` disarms takeover monitoring while the owner types.
Submission waits for native input to unwind and for 350 ms of owner inactivity; a
stationary pointer over Send does not prevent continuation.

A native pre-executor refusal can include `precheck.dispatched: false`. For an
`owner_hold:` failure with no `after`, document result or typed characters, this proves
that the specific request sent no input and allows observation/replanning. A hold after
native execution starts omits this marker: uncertain mutations still block automatic
replay and completion claims. Bounded text reads and waits cannot leave partial mutations.

End-session audit counters now include perception calls/time, action time, checkpoint
writes and reused read screens, alongside model calls and planning time. Read-screen reuse
is limited to successful native read-only text retrieval within 500 ms, unchanged control
generation, and no queued expectation. Every later mutation retains a fresh precheck;
completion still takes a fresh observation. Identical successfully persisted checkpoints
are not rewritten. No model or thinking setting is changed.

### Fullscreen evidence and bounded cycle recovery (2026-10-22)

`screen_state.window_fullscreen` is an optional boolean from the perceived native
window's `AXFullScreen` attribute. Missing or null means unknown, never false. Strings,
numbers and other types are rejected. The native reader only accepts a CFBoolean from
an AXWindow; page text, menu labels and window geometry cannot supply this evidence.
It remains available when screenshots are withheld. The field participates in change
detection and is shown explicitly in the planner's screen header.

`observe.expect.fullscreen` (also supported in routine expectations) accepts the strings
`"true"` or `"false"`. Unknown state satisfies neither. After a fullscreen shortcut the
planner observes the desired state instead of repeatedly toggling it. Persistent owner
directions remain present, with explicit instruction to continue the original task once
a one-time requested state is reached.

The first detected navigation cycle gets one fresh-observation/replan opportunity per
session, with a visible recovery status and a `computer_cycle_recovery` audit event.
Transitions from that cycle are blocked on the same semantic screen, ignoring element
ID renumbering. Escape remains available to dismiss a menu. All new input still crosses
the ordinary guard, permission and precheck path; this is never an automatic retry.
Unknown action outcomes cannot enter cycle recovery. A further cycle or repeated blocked
proposals still stops. Stop, denials, task completion checks, model/step/time budgets and
checkpoint uncertainty are unchanged; recovery does not count as completed task progress.
