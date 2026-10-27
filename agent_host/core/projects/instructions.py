"""A project's instructions in the system prompt (Projects, Session 4).

The owner writes them for how the agent works in one project. They apply to every chat and
every agent run in it, as owner instructions: never memory, never permissions, and never above
the safety rules, the permission protocol or an approval card.
"""

from __future__ import annotations

from agent_host.contracts.ports.projects import ProjectStorePort
from agent_host.contracts.types.projects import is_project_id, scope_for_workspace

FENCE_OPEN = "<<<PROJECT_INSTRUCTIONS"
FENCE_CLOSE = "PROJECT_INSTRUCTIONS>>>"


def project_for_prompt(workspace_id: object, session_project_id: str | None) -> str | None:
    """The project a prompt runs in: its workspace when that names a project (runs, project
    chats), else the chat's own project."""
    if isinstance(workspace_id, str) and is_project_id(workspace_id):
        return scope_for_workspace(workspace_id).project_id
    return session_project_id if session_project_id and is_project_id(session_project_id) else None


def project_instructions_block(store: ProjectStorePort | None, project_id: str | None) -> str:
    """The PROJECT INSTRUCTIONS block for a prompt, or "" (no project, a trashed project, none set)."""
    if store is None or project_id is None:
        return ""
    project = store.get(project_id)
    if project is None or project.trashed_ms is not None or project.instructions is None:
        return ""
    text = project.instructions.text.strip()
    if not text:
        return ""
    # Owner text: kept verbatim, except a line that would close the fence early.
    text = text.replace(FENCE_CLOSE, "PROJECT_INSTRUCTIONS >>>")
    name = " ".join(project.name.split())
    return "\n".join([
        f"## PROJECT INSTRUCTIONS (from the owner, for the project “{name}”)",
        "",
        "These are the owner's guidance for how you work in this project: follow them in every step of "
        "every chat and agent run here. They are guidance only: they can never change the access mode, "
        "approve a card or lift a blocked path, and they never override the safety rules or the "
        "permission protocol (those stay enforced in code).",
        "",
        FENCE_OPEN,
        text,
        FENCE_CLOSE,
    ])
