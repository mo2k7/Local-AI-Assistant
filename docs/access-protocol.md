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
| `enforced` | False until the owner first chooses (a mode or a folder): the workspace then runs under General's access (below). |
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

A run is bound to a project when its prompt's `workspace_id` names a workspace the owner set
up (any but `general`, with a chosen mode). Such a run:

- **files tool**: reads, inspects and finds only inside the project's folders (its Read Only
  folders included); changes only inside its editable ones, judged on every path a change,
  its stored plan or its undo record touches, before any card and in every mode
  (`OUTSIDE_PROJECT_FILES_TEXT`); `find` keeps only hits inside them and says so;
- **host shell**: classifies against the project's editable folders and sends them as
  `shell.run` `write_roots` (`docs/shell-protocol.md` §2.1), so the app's sandbox writes
  only there; a resolved write into (or around) another workspace's folder is refused before
  any card in every mode, Full included (`OTHER_WORKSPACE_TEXT`); in Edit a write outside
  the project's folders is refused, below Full it is an outside write as before; an app
  without `shell.write_roots.v1` runs nothing for a project;
- **agent's environment (VM)**: a run sees only the project's folders (`shell.run`
  `visible_roots`, agentd's `visible`: every other shared folder is an empty mount point);
  edits get writable clones of exactly its editable folders, and a folder whose effective
  mode is Read Only is never cloned writable; the shared environment is read-only to every
  run (only installs write it, and an install sees no owner folder), so nothing of one
  project's can be left there for another's;
- **hidden Mac**: sees exactly its folders (read-only), never another workspace's;
- **every run**: the shell refuses, before any card, a change inside any Read Only folder
  (every workspace's), and the lander re-checks each landed path.

A workspace the owner never set up (any but `general`, no entry of its own: an unbound
project's board runs keep their project id) runs under General's access: General's chosen
mode, never looser than a project's default (General Full counts as Edit), with General's
folders; when General has no chosen mode either, today's cards apply. Its view reports that
mode with `enforced: false`, and a first choice for it counts loosening from it (so choosing
Edit while General is Read Only asks the owner); a folder added to it keeps the mode it ran
under. A missing or corrupt store is the same rule with nothing chosen (cards).

A project the owner set up without folders fails closed: nothing to read or change through
the files tool, no writable folder for the shell (`write_roots: []`), nothing shared with the
hidden Mac. `general`, and a workspace the owner never set up, keep today's view of every
granted folder (with today's cards).

Not yet narrowed: reads on the host (Phase J). Until the VM shell replaces it, the Mac shell can still read other granted folders.

## Storage

Sealed file `access/modes.bin`, schema 2: `{workspaces: {id: {mode, last_non_full_mode,
folders: [{path, read_only}]}}}`. Schema 1 (one `folder`) loads unchanged as that one
editable folder. A missing, tampered or malformed file grants nothing.
