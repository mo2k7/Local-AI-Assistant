"""The task scope displayed for owner approval, independent of model action plans."""

from dataclasses import dataclass
import re
from typing import Any, Mapping


@dataclass(frozen=True)
class TaskScope:
    mode: str = "standard"
    hosts: tuple[str, ...] = ()
    apps: tuple[str, ...] = ()
    windows: tuple[str, ...] = ()

    @classmethod
    def from_mapping(cls, raw: Mapping[str, Any] | None = None) -> "TaskScope":
        if raw is None:
            return cls()
        if not isinstance(raw, Mapping) or set(raw) - {"mode", "hosts", "apps", "windows"}:
            raise ValueError("Invalid task scope; only mode, hosts, apps and windows are accepted")
        mode = raw.get("mode", "standard")
        if mode not in ("standard", "research", "document_edit"):
            raise ValueError("Unknown task scope mode")
        lists = {}
        for key in ("hosts", "apps", "windows"):
            values = raw.get(key, [])
            if (
                not isinstance(values, list)
                or len(values) > 32
                or any(
                    not isinstance(v, str)
                    or not v.strip()
                    or len(v) > 500
                    or any(ord(c) < 32 or ord(c) == 127 for c in v)
                    for v in values
                )
            ):
                raise ValueError(f"Invalid scope {key}")
            lists[key] = tuple(dict.fromkeys(v.strip() for v in values))
        hosts = tuple(h.lower() for h in lists["hosts"])
        if any(
            not re.fullmatch(
                r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+", h
            )
            or len(h) > 253
            or h.replace(".", "").isdigit()
            for h in hosts
        ):
            raise ValueError("Scope hosts must be exact ASCII DNS names, without wildcards or URLs")
        if any(not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", a) for a in lists["apps"]):
            raise ValueError("Scope apps must be exact bundle identifiers")
        if mode == "research" and not hosts:
            raise ValueError("Research scope requires explicit hosts")
        if mode == "document_edit" and (not lists["apps"] or not lists["windows"]):
            raise ValueError("Document scope requires apps and exact window titles")
        if mode == "standard" and any(lists.values()):
            raise ValueError("Standard scope cannot carry unused resource allowances")
        if mode == "research" and (lists["apps"] or lists["windows"]):
            raise ValueError("Research scope cannot carry document editing resources")
        if mode == "document_edit" and hosts:
            raise ValueError("Document editing scope cannot carry web navigation allowances")
        return cls(mode, hosts, lists["apps"], lists["windows"])

    def approval_text(self) -> str:
        if self.mode == "research":
            return (
                "Read-only web research. Search/navigation on: "
                + ", ".join(self.hosts)
                + ". No purchases, messages, document edits or permission changes."
            )
        if self.mode == "document_edit":
            return (
                "Edit only windows: "
                + ", ".join(self.windows)
                + " in apps: "
                + ", ".join(self.apps)
                + ". No purchases, messages or permission changes."
            )
        return "General computer control. Consequential actions still need specific approval."

    def to_mapping(self) -> dict[str, object]:
        return {
            "mode": self.mode,
            "hosts": list(self.hosts),
            "apps": list(self.apps),
            "windows": list(self.windows),
        }


@dataclass(frozen=True)
class ComputerTaskRequest:
    """Immutable authorization snapshot, taken before the approval await."""

    task: str
    scope: TaskScope
    save_progress: bool = False
    resume_id: str | None = None

    @classmethod
    def from_mapping(cls, raw: Mapping[str, Any]) -> "ComputerTaskRequest":
        if set(raw) - {"task", "scope", "save_progress", "resume_id"}:
            raise ValueError("Unknown computer task option")
        task = raw.get("task")
        save = raw.get("save_progress", False)
        resume = raw.get("resume_id")
        if not isinstance(task, str) or not task.strip() or len(task) > 200000:
            raise ValueError("Computer task requires 1–200000 characters")
        if type(save) is not bool or (
            resume is not None
            and (not isinstance(resume, str) or not re.fullmatch(r"[a-f0-9]{32}", resume))
        ):
            raise ValueError("Invalid progress options")
        if resume is not None and not save:
            raise ValueError("Resume requires explicit encrypted progress permission")
        return cls(task.strip(), TaskScope.from_mapping(raw.get("scope")), save, resume)

    def approval_text(self) -> str:
        text = self.task + "\n\nRequested permissions: " + self.scope.approval_text()
        if self.save_progress:
            text += "\nSave encrypted task progress locally. Resume expires after seven days; expired files are removed on the next storage access."
        if self.resume_id is not None:
            text += (
                "\nResume checkpoint: " + self.resume_id + ". No prior action approvals carry over."
            )
        return text

    def launch_options(self) -> dict[str, Any]:
        result: dict[str, Any] = {}
        if self.scope != TaskScope():
            result["scope"] = self.scope.to_mapping()
        if self.save_progress:
            result["save_progress"] = True
        if self.resume_id is not None:
            result["resume_id"] = self.resume_id
        return result
