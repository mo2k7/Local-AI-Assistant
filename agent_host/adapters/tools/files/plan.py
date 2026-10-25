"""Tool plugin: files.

Validates and orders a list of file operations into an executable plan.
Validates locally, retaining the reviewed input order. Stores the plan in the shared
``InMemoryPlanStore`` so ``FileOperationEngine`` can later execute it.
"""

from __future__ import annotations

import logging
import time
import uuid
from pathlib import Path
from typing import Any, Mapping, Sequence

from agent_host.adapters.tools._path_security import default_blocked_set, normalize_user_path
from agent_host.contracts.ports.roots import BlockedSet
from agent_host.contracts.types.errors import AgentError, ErrorCode
from agent_host.contracts.types.result import Failure, Result, Success

logger = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants (mirrored from ToolExecutor)
# ---------------------------------------------------------------------------
_VALID_OP_KINDS = {"move", "rename", "delete", "copy"}
_OVERWRITE_POLICIES = {"fail", "rename", "overwrite"}

# ---------------------------------------------------------------------------
# Shared utility helpers
# ---------------------------------------------------------------------------


def _infer_plan_dependencies(
    ops: Sequence[dict[str, Any]],
) -> list[tuple[int, int]]:
    """Build abstract dependency edges using local path comparisons.

    Only returns forward dependency edges; input order satisfies them.
    """
    edges: set[tuple[int, int]] = set()
    for i, left in enumerate(ops):
        left_src = str(left.get("src", "")).strip()
        left_dest = str(left.get("dest") or "").strip()
        for j in range(i + 1, len(ops)):
            right = ops[j]
            right_src = str(right.get("src", "")).strip()
            right_dest = str(right.get("dest") or "").strip()
            if left_dest and right_src and left_dest == right_src:
                edges.add((i, j))
            if left_src and right_src and left_src == right_src:
                edges.add((i, j))
            if left_dest and right_dest and left_dest == right_dest:
                edges.add((i, j))
    return sorted(edges)


# ---------------------------------------------------------------------------
# Plugin
# ---------------------------------------------------------------------------


class FilePlanBuilder:
    """Self-contained plugin for the ``files`` tool.

    Validates a list of file operations, normalizes paths, infers
    dependencies, and preserves their input order. The resulting plan
    is stored in the shared plan store.
    """

    def __init__(
        self,
        *,
        plan_store: Any,
        allowed_roots: Sequence[Path],
        blocked: BlockedSet | None = None,
    ) -> None:
        self._blocked = blocked if blocked is not None else default_blocked_set()
        self._plan_store = plan_store
        self._allowed_roots: list[Path] = [
            r.expanduser().resolve(strict=False) for r in allowed_roots
        ]

    # ------------------------------------------------------------------
    # ToolPlugin protocol
    # ------------------------------------------------------------------

    @property
    def name(self) -> str:
        return "files"

    @property
    def description(self) -> str:
        return (
            "Validate and order file operations into an executable plan "
            "with dependency-aware ordering"
        )

    @property
    def input_schema(self) -> dict[str, Any]:
        return {
            "type": "object",
            "properties": {
                "ops": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "op": {
                                "type": "string",
                                "enum": ["move", "rename", "delete", "copy"],
                            },
                            "src": {"type": "string"},
                            "dest": {"type": "string"},
                            "overwrite_policy": {
                                "type": "string",
                                "enum": ["fail", "rename", "overwrite"],
                            },
                        },
                        "required": ["op", "src"],
                    },
                    "description": "Array of file operation objects",
                },
            },
            "required": ["ops"],
        }

    def execute(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        """Execute the files tool, returning Success or Failure."""
        try:
            return self._execute_inner(arguments)
        except Exception as exc:
            return Failure(
                AgentError(
                    code=ErrorCode.INTERNAL,
                    message=f"Unexpected error in files: {exc}",
                    source="files",
                )
            )

    def health_check(self) -> Result[bool]:
        return Success(True)

    # ------------------------------------------------------------------
    # Local operation validation
    # ------------------------------------------------------------------

    # ------------------------------------------------------------------
    # Internal
    # ------------------------------------------------------------------

    def _normalize_path(
        self,
        raw_path: str,
        *,
        must_exist: bool = False,
        operate_on_symlink_path: bool = False,
    ) -> Result[Path]:
        """Normalize a user path with security checks."""
        return normalize_user_path(
            raw_path,
            allowed_roots=self._allowed_roots,
            must_exist=must_exist,
            operate_on_symlink_path=operate_on_symlink_path,
            check_target_root=not operate_on_symlink_path,
            blocked=self._blocked,
        )

    def _execute_inner(self, arguments: Mapping[str, Any]) -> Result[dict[str, Any]]:
        # Prune expired plans and enforce capacity.
        self._plan_store.prune_expired()
        if self._plan_store.plan_count >= self._plan_store._max_plans:
            return Failure(
                AgentError(
                    code=ErrorCode.RATE_LIMITED,
                    message=(
                        f"Too many active plans ({self._plan_store.plan_count}). "
                        f"Execute or wait for existing plans to expire "
                        f"(TTL={int(self._plan_store._ttl_seconds)}s)."
                    ),
                    source="files",
                )
            )

        ops_raw = arguments.get("ops")
        if not isinstance(ops_raw, list) or not ops_raw:
            return Failure(
                AgentError(
                    code=ErrorCode.VALIDATION,
                    message="files requires a non-empty 'ops' array",
                    source="files",
                )
            )

        normalized_ops: list[dict[str, Any]] = []
        issues: list[str] = []

        for index, raw_op in enumerate(ops_raw):
            if not isinstance(raw_op, Mapping):
                issues.append(f"ops[{index}] must be an object")
                normalized_ops.append(
                    {
                        "op": "",
                        "src": "",
                        "dest": None,
                        "issues": ["op entry must be an object"],
                        "valid": False,
                    }
                )
                continue

            op_kind = str(raw_op.get("op", "")).strip().lower()
            src_raw = str(raw_op.get("src", "")).strip()
            dest_value = raw_op.get("dest")
            dest_raw = str(dest_value).strip() if dest_value is not None else ""
            overwrite_policy_raw = str(raw_op.get("overwrite_policy", "fail")).strip().lower()
            entry_issues: list[str] = []

            if op_kind not in _VALID_OP_KINDS:
                entry_issues.append(f"op must be one of {', '.join(sorted(_VALID_OP_KINDS))}")
            if not src_raw:
                entry_issues.append("src is required")
            if overwrite_policy_raw not in _OVERWRITE_POLICIES:
                allowed = ", ".join(sorted(_OVERWRITE_POLICIES))
                entry_issues.append(f"overwrite_policy must be one of {allowed}")

            # Normalize source path.
            src_path_result = normalize_user_path(
                src_raw,
                allowed_roots=self._allowed_roots,
                must_exist=False,
                operate_on_symlink_path=(op_kind in ("delete", "move")),
                check_target_root=op_kind not in ("delete", "move"),
                blocked=self._blocked,
            )
            if not isinstance(src_path_result, Failure):
                src_path = src_path_result.unwrap()
            else:
                # Fallback: keep raw path for error reporting.
                if src_raw and "\x00" not in src_raw:
                    try:
                        src_path = Path(src_raw)
                    except (OSError, RuntimeError, ValueError):
                        src_path = Path(".")
                else:
                    src_path = Path(".")
                entry_issues.append(src_path_result.error.message)

            # Normalize destination path (not needed for delete).
            dest_path: Path | None = None
            if op_kind != "delete":
                if not dest_raw:
                    entry_issues.append(f"dest is required for {op_kind}")
                else:
                    dest_path_result = normalize_user_path(
                        dest_raw,
                        allowed_roots=self._allowed_roots,
                        must_exist=False,
                        blocked=self._blocked,
                    )
                    if not isinstance(dest_path_result, Failure):
                        dest_path = dest_path_result.unwrap()
                    else:
                        entry_issues.append(dest_path_result.error.message)

            normalized_ops.append(
                {
                    "op": op_kind,
                    "src": str(src_path),
                    "dest": str(dest_path) if dest_path else None,
                    "overwrite_policy": overwrite_policy_raw,
                    "issues": entry_issues,
                    "valid": not entry_issues,
                }
            )
            issues.extend(f"ops[{index}]: {issue}" for issue in entry_issues)

        # Preserve the reviewed input order. All inferred dependencies point forward.
        dependency_edges = _infer_plan_dependencies(normalized_ops)
        score = len(normalized_ops) + len(dependency_edges)
        complexity = {
            "score": score,
            "level": "low" if score <= 3 else "medium" if score <= 8 else "high",
            "strategy": "input_order",
            "factors": {"op_count": len(normalized_ops), "dependency_count": len(dependency_edges)},
        }
        ordered_ops = [
            {**op, "source_index": index, "planner_step": index + 1}
            for index, op in enumerate(normalized_ops)
        ]

        # Store plan.
        plan_id = f"plan-{uuid.uuid4().hex[:12]}"
        self._plan_store.store_plan(
            plan_id,
            {
                "created_at": time.time(),
                "ops": ordered_ops,
                "issues": issues,
                "complexity": complexity,
            },
        )

        return Success(
            {
                "ok": not issues,
                "plan_id": plan_id,
                "ops": ordered_ops,
                "issues": issues,
                "complexity": complexity,
                "approval_required": True,
            }
        )
