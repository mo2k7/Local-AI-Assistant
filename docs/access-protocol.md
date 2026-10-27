# Access modes and workspace folders: `access.*`

The owner's access mode per workspace, and the folders each workspace binds (agent
environment, Phase E; Projects). App RPCs on the authenticated connection only (D-21): no
tool exposes them, so the model can never change a mode or a folder. Backend:
`agent_host/adapters/access/` (sealed store, purpose key `access`). App:
`AccessModesModel` (`ui/AIAgentUI/Views/AgentEnvironment/AccessModesModel.swift`).

## The workspace view

Every RPC answers with one workspace's view (`access.list` with all of them as `modes`):

| Field | Meaning |
|---|---|
| `workspace_id` | 1–64 of `A-Z a-z 0-9 . _ -`; `general` is the chat without a project. |
| `mode` | `read_only`, `edit` or `full`. |
| `last_non_full_mode` | What Full returns to on relaunch (Full never survives one). |
| `enforced` | False until the owner first chooses (a mode or a folder): today's cards apply. |
| `folders` | `[{path, read_only, mode}]` in the order they were added; the first is the primary. `mode` is the folder's effective mode: the workspace's, or `read_only` when the folder is marked Read Only (a folder's own flag only ever tightens). `general` has none. |
| `folder` | The first folder's path, or null (callers that predate several folders). |

## Methods

| Method | Params | Owner auth |
|---|---|---|
| `access.get` | `workspace_id` | never |
| `access.list` | — | never |
| `access.set` | `workspace_id`, `mode`, `folder`? | when loosening (toward Full), and when `folder` (the older call) is new to the workspace: it is added, and adding loosens |
| `access.add_folder` | `workspace_id`, `folder`, `read_only`? (false) | always: adding a folder loosens |
| `access.remove_folder` | `workspace_id`, `folder` | only when the folder's effective mode is Read Only: removing it lifts that protection for every run |
| `access.set_folder` | `workspace_id`, `folder`, `read_only` | only when clearing Read Only |

Owner auth is the `tool.confirm` claim (`owner_authenticated` today, the signed `owner_auth`
envelope in Phase 8), verified for exactly this method and request. Every change is audited
before it happens (`access.changed`, `access.folder_added`, `access.folder_removed`,
`access.folder_changed`), and broadcast as the `access.changed` event
`{workspace_id, mode, folders}`.

## Folder rules

A folder is stored as its real path and must:

- exist and be a folder (`not_found`, `folder_problem: folder_not_found`);
- sit inside a granted folder (`outside_ceiling`, `folder_not_granted`): the app grants it
  first (`WorkspaceFolderGrant`);
- never be, or hold, an always-blocked location: `~/.ssh`, `~/Library` (iCloud Drive and
  CloudStorage provider folders excepted, as everywhere), the agent's own install and
  stores, … (`blocked_path`, `folder_blocked`); with no blocked set, no folder is accepted;
- belong to no other workspace: the same folder, one inside it or one holding it
  (`locked`, `folder_in_use`, with the holder's `workspace_id`), so one project's Read Only
  never quietly tightens another's folder;
- not repeat or nest inside one of this workspace's folders (`invalid_params`, `folder_exists`);
- keep the workspace at 16 folders or fewer (`cap`, `too_many_folders`).

`general` takes no folders (`invalid_params`). Removing the last folder is allowed: the
workspace then has no folder and fails closed: its runs may change nothing and share nothing
with the hidden Mac (unlike `general`, and unlike a workspace the owner never set up, which
keep today's view of the granted folders).

## What the folders mean for a run

A run bound to a workspace with folders (its prompt's `workspace_id`):

- edits in the agent's environment get writable clones of exactly its editable folders;
  a folder whose effective mode is Read Only is never cloned writable;
- the shell refuses, before any card, a change inside any Read Only folder (every
  workspace's, for every run), and the lander re-checks each landed path;
- the hidden Mac sees exactly its folders (read-only), never another workspace's.

A workspace without folders (`general`) keeps today's view of every granted folder.
Not yet scoped per workspace: the files tool (next slice), the host shell's writes (next
slice) and the Linux environment's read view (the slice after). Until the VM shell
replaces it, the Mac shell can still read other granted folders.

## Storage

Sealed file `access/modes.bin`, schema 2: `{workspaces: {id: {mode, last_non_full_mode,
folders: [{path, read_only}]}}}`. Schema 1 (one `folder`) loads unchanged as that one
editable folder. A missing, tampered or malformed file grants nothing.
