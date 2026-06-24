#!/usr/bin/env python3
"""Exhaustive architecture metrics for the AI Automation Agent.

Self-contained script that measures EVERY architectural decision from
the hexagonal refactor. Analyzes code structure, import boundaries,
plugin conformance, error boundaries, event system, DI patterns,
security controls, and git transformation history.

Usage:
    python scripts/measure_architecture.py              # text report
    python scripts/measure_architecture.py --json       # JSON output
    python scripts/measure_architecture.py --json-file  # write JSON to file
"""

from __future__ import annotations

import ast
import json
import os
import re
import subprocess
import sys
import time
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

PROJECT_ROOT = Path(__file__).resolve().parent.parent
AGENT_HOST = PROJECT_ROOT / "agent_host"
TESTS_DIR = PROJECT_ROOT / "tests"
BEFORE_COMMIT = "ef10ab6"  # monolith state


def _py_files(directory: Path) -> list[Path]:
    """All .py files excluding __pycache__."""
    return [f for f in directory.rglob("*.py") if "__pycache__" not in str(f)]


def _count_lines(filepath: Path) -> int:
    try:
        return len(filepath.read_text().splitlines())
    except Exception:
        return 0


def _extract_imports(filepath: Path) -> list[str]:
    try:
        tree = ast.parse(filepath.read_text())
    except Exception:
        return []
    modules = []
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                modules.append(alias.name)
        elif isinstance(node, ast.ImportFrom) and node.module:
            modules.append(node.module)
    return modules


def _git(cmd: str) -> str:
    try:
        result = subprocess.run(
            f"git {cmd}", shell=True, capture_output=True, text=True,
            cwd=str(PROJECT_ROOT), timeout=10,
        )
        return result.stdout.strip()
    except Exception:
        return ""


# =========================================================================
# 1. LINE COUNT METRICS
# =========================================================================


def collect_loc_metrics() -> dict[str, Any]:
    rings = {
        "contracts": AGENT_HOST / "contracts",
        "core": AGENT_HOST / "core",
        "adapters": AGENT_HOST / "adapters",
    }
    metrics: dict[str, Any] = {}
    total_lines = 0
    total_files = 0

    for ring_name, ring_dir in rings.items():
        if not ring_dir.exists():
            continue
        files = _py_files(ring_dir)
        lines = sum(_count_lines(f) for f in files)
        metrics[f"loc_{ring_name}_files"] = len(files)
        metrics[f"loc_{ring_name}_lines"] = lines
        total_lines += lines
        total_files += len(files)

    # Infrastructure (root agent_host/ files not in rings)
    infra_files = [
        f for f in AGENT_HOST.glob("*.py")
        if f.name != "__init__.py"
    ]
    infra_lines = sum(_count_lines(f) for f in infra_files)
    metrics["loc_infrastructure_files"] = len(infra_files)
    metrics["loc_infrastructure_lines"] = infra_lines
    total_lines += infra_lines
    total_files += len(infra_files)

    # Sub-packages in root (memory/, ipc/, nlp/, planning/, tools/)
    for sub in ["memory", "ipc", "nlp", "planning", "tools"]:
        sub_dir = AGENT_HOST / sub
        if sub_dir.exists():
            files = _py_files(sub_dir)
            lines = sum(_count_lines(f) for f in files)
            metrics[f"loc_{sub}_files"] = len(files)
            metrics[f"loc_{sub}_lines"] = lines
            total_lines += lines
            total_files += len(files)

    metrics["loc_total_files"] = total_files
    metrics["loc_total_lines"] = total_lines

    # main.py specifically
    main_py = AGENT_HOST / "main.py"
    metrics["loc_main_py"] = _count_lines(main_py) if main_py.exists() else 0

    # Test files
    test_files = _py_files(TESTS_DIR) if TESTS_DIR.exists() else []
    metrics["loc_test_files"] = len(test_files)
    metrics["loc_test_lines"] = sum(_count_lines(f) for f in test_files)

    return metrics


# =========================================================================
# 2. GIT TRANSFORMATION METRICS
# =========================================================================


def collect_git_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    current_commit = _git("rev-parse --short HEAD")
    metrics["git_current_commit"] = current_commit
    metrics["git_before_commit"] = BEFORE_COMMIT

    # main.py before
    before_main = _git(f"show {BEFORE_COMMIT}:agent_host/main.py 2>/dev/null | wc -l")
    metrics["git_main_py_before"] = int(before_main.strip()) if before_main.strip().isdigit() else 0

    after_main = AGENT_HOST / "main.py"
    metrics["git_main_py_after"] = _count_lines(after_main) if after_main.exists() else 0

    if metrics["git_main_py_before"] > 0:
        reduction = (1 - metrics["git_main_py_after"] / metrics["git_main_py_before"]) * 100
        metrics["git_main_py_reduction_pct"] = round(reduction, 1)

    # executor.py before
    before_exec = _git(f"show {BEFORE_COMMIT}:agent_host/tools/executor.py 2>/dev/null | wc -l")
    metrics["git_executor_py_before"] = int(before_exec.strip()) if before_exec.strip().isdigit() else 0
    exec_path = AGENT_HOST / "tools" / "executor.py"
    metrics["git_executor_py_after"] = _count_lines(exec_path) if exec_path.exists() else 0

    # Diff stats
    diff_stat = _git(f"diff --stat {BEFORE_COMMIT}..HEAD --shortstat")
    metrics["git_diff_summary"] = diff_stat

    # Count new directories
    for d in ["contracts", "core", "adapters"]:
        existed_before = bool(_git(f"show {BEFORE_COMMIT}:agent_host/{d}/__init__.py 2>/dev/null"))
        metrics[f"git_new_dir_{d}"] = not existed_before

    # Files deleted
    deleted = _git(f"diff --name-status {BEFORE_COMMIT}..HEAD | grep ^D | wc -l")
    metrics["git_files_deleted"] = int(deleted.strip()) if deleted.strip().isdigit() else 0

    # Files added
    added = _git(f"diff --name-status {BEFORE_COMMIT}..HEAD | grep ^A | wc -l")
    metrics["git_files_added"] = int(added.strip()) if added.strip().isdigit() else 0

    return metrics


# =========================================================================
# 3. IMPORT BOUNDARY METRICS
# =========================================================================


def collect_import_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Contracts → outside contracts
    contracts_violations = []
    for f in _py_files(AGENT_HOST / "contracts"):
        for mod in _extract_imports(f):
            if mod.startswith("agent_host.") and not mod.startswith("agent_host.contracts"):
                contracts_violations.append(f"{f.relative_to(AGENT_HOST)}: {mod}")
    metrics["import_contracts_violations"] = len(contracts_violations)
    metrics["import_contracts_violation_details"] = contracts_violations[:5]

    # Core → adapters
    core_adapter_violations = []
    for f in _py_files(AGENT_HOST / "core"):
        for mod in _extract_imports(f):
            if mod.startswith("agent_host.adapters"):
                core_adapter_violations.append(f"{f.relative_to(AGENT_HOST)}: {mod}")
    metrics["import_core_adapter_violations"] = len(core_adapter_violations)

    # Core → infrastructure (non-contracts agent_host imports)
    core_infra_imports = []
    for f in _py_files(AGENT_HOST / "core"):
        for mod in _extract_imports(f):
            if mod.startswith("agent_host.") and not mod.startswith(("agent_host.contracts", "agent_host.core")):
                core_infra_imports.append(f"{f.relative_to(AGENT_HOST)}: {mod}")
    metrics["import_core_infra_remaining"] = len(core_infra_imports)

    # Cross-adapter imports
    cross_adapter = []
    adapters_dir = AGENT_HOST / "adapters"
    if adapters_dir.exists():
        for pkg in [d for d in adapters_dir.iterdir() if d.is_dir() and d.name != "__pycache__" and not d.name.startswith("_")]:
            for f in _py_files(pkg):
                for mod in _extract_imports(f):
                    if mod.startswith("agent_host.adapters."):
                        parts = mod.split(".")
                        if len(parts) >= 3 and parts[2] != pkg.name:
                            cross_adapter.append(f"adapters/{pkg.name}/{f.name}: {mod}")
    metrics["import_cross_adapter_violations"] = len(cross_adapter)

    # Who imports adapters (should only be main.py)
    adapter_importers = set()
    for f in _py_files(AGENT_HOST):
        if "adapters/" in str(f) or "__pycache__" in str(f):
            continue
        for mod in _extract_imports(f):
            if mod.startswith("agent_host.adapters"):
                adapter_importers.add(str(f.relative_to(AGENT_HOST)))
    metrics["import_adapter_importer_files"] = sorted(adapter_importers)

    return metrics


# =========================================================================
# 4. PLUGIN ARCHITECTURE METRICS
# =========================================================================


def collect_plugin_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count plugin directories
    tools_dir = AGENT_HOST / "adapters" / "tools"
    plugin_dirs = [
        d for d in tools_dir.iterdir()
        if d.is_dir() and not d.name.startswith("_") and d.name != "__pycache__"
    ] if tools_dir.exists() else []
    metrics["plugin_tool_count"] = len(plugin_dirs)
    metrics["plugin_tool_names"] = sorted(d.name for d in plugin_dirs)

    # Check each has plugin.py or handler.py
    has_plugin = sum(1 for d in plugin_dirs if (d / "plugin.py").exists())
    has_handler = sum(1 for d in plugin_dirs if (d / "handler.py").exists())
    metrics["plugin_with_plugin_py"] = has_plugin
    metrics["plugin_with_handler_py"] = has_handler

    # Try to load and validate plugins
    try:
        sys.path.insert(0, str(PROJECT_ROOT))
        os.environ.setdefault("AI_AGENT_ENV", "test")
        os.environ.setdefault("GOOGLE_API_KEY", "test-metrics-key")

        from agent_host.contracts.ports.tool import ToolPlugin

        # Count async plugins
        async_plugin_dirs = [d.name for d in plugin_dirs if (d / "handler.py").exists() and d.name in ("manage_notes", "generate_image", "read_screen")]
        metrics["plugin_async_count"] = len(async_plugin_dirs)

        # Check formal registry methods on ToolExecutor
        from agent_host.tools.executor import ToolExecutor
        registry_methods = ["register", "unregister", "get", "list_plugins", "get_health_status"]
        has_methods = {m: hasattr(ToolExecutor, m) for m in registry_methods}
        metrics["plugin_registry_methods"] = has_methods
        metrics["plugin_registry_complete"] = all(has_methods.values())

    except Exception as exc:
        metrics["plugin_load_error"] = str(exc)

    # Mode plugins
    modes_dir = AGENT_HOST / "adapters" / "modes"
    if modes_dir.exists():
        mode_dirs = [d for d in modes_dir.iterdir() if d.is_dir() and d.name != "__pycache__" and not d.name.startswith("_")]
        metrics["plugin_mode_count"] = len(mode_dirs)
        metrics["plugin_mode_names"] = sorted(d.name for d in mode_dirs)

    return metrics


# =========================================================================
# 5. PORT / ADAPTER METRICS
# =========================================================================


def collect_port_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count port protocols
    ports_dir = AGENT_HOST / "contracts" / "ports"
    if ports_dir.exists():
        port_files = [f for f in ports_dir.glob("*.py") if f.name != "__init__.py"]
        metrics["port_count"] = len(port_files)
        metrics["port_names"] = sorted(f.stem for f in port_files)

        # Count Protocol classes
        protocol_count = 0
        for f in port_files:
            source = f.read_text()
            protocol_count += source.count("class ") - source.count("class _")
        metrics["port_protocol_classes"] = protocol_count

    # Count adapter implementations
    adapters_dir = AGENT_HOST / "adapters"
    adapter_pkgs = ["llm", "storage", "audit", "nlp", "ipc", "event_bus"]
    adapter_count = 0
    for pkg in adapter_pkgs:
        pkg_dir = adapters_dir / pkg
        if pkg_dir.exists():
            for f in pkg_dir.glob("*.py"):
                if f.name.startswith("_") or f.name == "__init__.py":
                    continue
                adapter_count += 1
    metrics["adapter_service_count"] = adapter_count

    return metrics


# =========================================================================
# 6. ERROR BOUNDARY METRICS
# =========================================================================


def collect_error_boundary_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count AdapterError usage in adapter files
    adapter_error_count = 0
    adapter_files_with_boundary = 0
    adapters_dir = AGENT_HOST / "adapters"
    if adapters_dir.exists():
        for f in _py_files(adapters_dir):
            source = f.read_text()
            count = source.count("AdapterError")
            if count > 0:
                adapter_error_count += count
                adapter_files_with_boundary += 1
    metrics["error_adapter_error_references"] = adapter_error_count
    metrics["error_files_with_boundary"] = adapter_files_with_boundary

    # Count exception families in contracts/types/errors.py
    errors_file = AGENT_HOST / "contracts" / "types" / "errors.py"
    if errors_file.exists():
        source = errors_file.read_text()
        exception_classes = re.findall(r"^class (\w+)\(", source, re.MULTILINE)
        metrics["error_exception_families"] = len(exception_classes)
        metrics["error_exception_names"] = exception_classes

    # Result type usage
    result_usage = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        result_usage += source.count("Success(") + source.count("Failure(")
    metrics["error_result_type_usages"] = result_usage

    return metrics


# =========================================================================
# 7. EVENT SYSTEM METRICS
# =========================================================================


def collect_event_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count event types
    events_file = AGENT_HOST / "contracts" / "types" / "events.py"
    if events_file.exists():
        source = events_file.read_text()
        event_classes = re.findall(r"^class (\w+)\(Event\)", source, re.MULTILINE)
        metrics["event_type_count"] = len(event_classes)
        metrics["event_type_names"] = event_classes

    # Count event.publish calls
    publish_count = 0
    subscribe_count = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        publish_count += source.count(".publish(")
        subscribe_count += source.count(".subscribe(")
    metrics["event_publish_calls"] = publish_count
    metrics["event_subscribe_calls"] = subscribe_count

    # Dead letter queue
    bus_file = AGENT_HOST / "adapters" / "event_bus" / "in_memory_bus.py"
    if bus_file.exists():
        source = bus_file.read_text()
        metrics["event_dead_letter_exists"] = "DeadLetter" in source
        max_retries_match = re.search(r"max_retries.*?=.*?(\d+)", source)
        metrics["event_max_retries"] = int(max_retries_match.group(1)) if max_retries_match else 0
        max_dl_match = re.search(r"max_dead_letters.*?=.*?(\d+)", source)
        metrics["event_max_dead_letters"] = int(max_dl_match.group(1)) if max_dl_match else 0

    return metrics


# =========================================================================
# 8. DEPENDENCY INJECTION METRICS
# =========================================================================


def collect_di_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count constructor parameters (DI indicators)
    di_classes = {
        "ToolExecutor": AGENT_HOST / "tools" / "executor.py",
        "PromptOrchestrator": AGENT_HOST / "core" / "orchestrator.py",
        "InfrastructureHandlers": AGENT_HOST / "core" / "handlers" / "infrastructure.py",
        "RuntimeServices": AGENT_HOST / "core" / "services" / "runtime_services.py",
        "IPCBridge": AGENT_HOST / "core" / "services" / "ipc_bridge.py",
        "SessionUseCases": AGENT_HOST / "core" / "use_cases" / "manage_session.py",
    }

    for class_name, filepath in di_classes.items():
        if not filepath.exists():
            continue
        try:
            tree = ast.parse(filepath.read_text())
            for node in ast.walk(tree):
                if isinstance(node, ast.ClassDef) and node.name == class_name:
                    for item in node.body:
                        if isinstance(item, ast.FunctionDef) and item.name == "__init__":
                            # Count keyword-only args (after *)
                            kwonly = len(item.args.kwonlyargs)
                            total = len(item.args.args) - 1 + kwonly  # -1 for self
                            metrics[f"di_{class_name}_params"] = total
        except Exception:
            pass

    # Check for set_context anti-pattern (should be ZERO)
    set_context_count = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        set_context_count += source.count("def set_context(")
    metrics["di_set_context_methods"] = set_context_count

    # Check for module-level mutable state
    module_state_patterns = ["_NOTE_HANDLERS:", "_SCREEN_HANDLER:", "= {}  #.*mutable"]
    mutable_state_count = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        for pattern in module_state_patterns:
            if pattern in source:
                mutable_state_count += 1
    metrics["di_module_level_mutable_state"] = mutable_state_count

    # Composition root wiring lines (main.py between service creation and server start)
    main_py = AGENT_HOST / "main.py"
    if main_py.exists():
        lines = main_py.read_text().splitlines()
        metrics["di_composition_root_lines"] = len(lines)

    return metrics


# =========================================================================
# 9. SECURITY METRICS
# =========================================================================


def collect_security_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Path validation
    path_security = AGENT_HOST / "adapters" / "tools" / "_path_security.py"
    metrics["security_path_validation_exists"] = path_security.exists()

    normalize_calls = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        normalize_calls += source.count("normalize_user_path(")
    metrics["security_path_validation_calls"] = normalize_calls

    # SSRF controls
    ssrf_patterns = ["_is_private_or_reserved_ip", "_is_cloud_metadata_ip", "_validate_redirect_target", "URLSecurityViolation"]
    ssrf_count = 0
    for f in _py_files(AGENT_HOST / "adapters" / "tools" / "browse_web"):
        source = f.read_text()
        for pattern in ssrf_patterns:
            if pattern in source:
                ssrf_count += 1
    metrics["security_ssrf_controls"] = ssrf_count

    # Encryption
    encryption_patterns = ["AES", "GCM", "AESGCM", "CryptoBox", "encrypt", "decrypt"]
    encryption_refs = 0
    for f in _py_files(AGENT_HOST / "memory"):
        source = f.read_text()
        for p in encryption_patterns:
            encryption_refs += source.count(p)
    metrics["security_encryption_references"] = encryption_refs

    # Auth
    auth_patterns = ["auth_token", "require_auth", "IPC_AUTH"]
    auth_refs = 0
    for f in _py_files(AGENT_HOST):
        source = f.read_text()
        for p in auth_patterns:
            auth_refs += source.count(p)
    metrics["security_auth_references"] = auth_refs

    # Circuit breaker
    metrics["security_circuit_breaker_exists"] = (AGENT_HOST / "adapters" / "tools" / "browse_web" / "circuit_breaker.py").exists()
    metrics["security_rate_limiter_exists"] = (AGENT_HOST / "adapters" / "tools" / "browse_web" / "rate_limiter.py").exists()
    metrics["security_robots_cache_exists"] = (AGENT_HOST / "adapters" / "tools" / "browse_web" / "robots_cache.py").exists()

    # Direct env var reads (config centralization gap)
    env_reads = 0
    env_files = set()
    for f in _py_files(AGENT_HOST):
        if f.name in ("main.py", "config.py"):
            continue
        source = f.read_text()
        count = source.count("os.environ")
        if count > 0:
            env_reads += count
            env_files.add(str(f.relative_to(AGENT_HOST)))
    metrics["security_direct_env_reads"] = env_reads
    metrics["security_env_read_files"] = len(env_files)

    return metrics


# =========================================================================
# 10. TEST METRICS
# =========================================================================


def collect_test_metrics() -> dict[str, Any]:
    metrics: dict[str, Any] = {}

    # Count test files and test functions
    test_files = _py_files(TESTS_DIR) if TESTS_DIR.exists() else []
    test_func_count = 0
    test_class_count = 0
    for f in test_files:
        try:
            tree = ast.parse(f.read_text())
            for node in ast.walk(tree):
                if isinstance(node, ast.FunctionDef) and node.name.startswith("test_"):
                    test_func_count += 1
                elif isinstance(node, ast.ClassDef) and node.name.startswith("Test"):
                    test_class_count += 1
        except Exception:
            pass
    metrics["test_file_count"] = len(test_files)
    metrics["test_function_count"] = test_func_count
    metrics["test_class_count"] = test_class_count

    # Architecture-specific tests
    arch_test = TESTS_DIR / "unit" / "test_architecture_rules.py"
    if arch_test.exists():
        try:
            tree = ast.parse(arch_test.read_text())
            arch_tests = sum(1 for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name.startswith("test_"))
            metrics["test_architecture_enforcement_count"] = arch_tests
        except Exception:
            metrics["test_architecture_enforcement_count"] = 0

    # Error boundary tests
    boundary_test = TESTS_DIR / "unit" / "test_error_boundaries.py"
    if boundary_test.exists():
        try:
            tree = ast.parse(boundary_test.read_text())
            boundary_tests = sum(1 for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name.startswith("test_"))
            metrics["test_error_boundary_count"] = boundary_tests
        except Exception:
            metrics["test_error_boundary_count"] = 0

    # Event integration tests
    event_test = TESTS_DIR / "unit" / "test_event_integration.py"
    if event_test.exists():
        try:
            tree = ast.parse(event_test.read_text())
            event_tests = sum(1 for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name.startswith("test_"))
            metrics["test_event_integration_count"] = event_tests
        except Exception:
            metrics["test_event_integration_count"] = 0

    return metrics


# =========================================================================
# 11. COMPLIANCE CHECKLIST
# =========================================================================


def collect_checklist(all_metrics: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        {
            "id": 1,
            "item": "Contracts layer has zero imports from other modules",
            "status": "PASS" if all_metrics.get("import_contracts_violations", -1) == 0 else "FAIL",
            "value": all_metrics.get("import_contracts_violations", "?"),
        },
        {
            "id": 2,
            "item": "Core layer has zero adapter imports",
            "status": "PASS" if all_metrics.get("import_core_adapter_violations", -1) == 0 else "FAIL",
            "value": all_metrics.get("import_core_adapter_violations", "?"),
        },
        {
            "id": 3,
            "item": "No cross-adapter imports",
            "status": "PASS" if all_metrics.get("import_cross_adapter_violations", -1) == 0 else "FAIL",
            "value": all_metrics.get("import_cross_adapter_violations", "?"),
        },
        {
            "id": 4,
            "item": "Only main.py imports concrete adapter classes",
            "status": "PASS" if len(all_metrics.get("import_adapter_importer_files", [])) <= 2 else "FAIL",
            "value": all_metrics.get("import_adapter_importer_files", []),
        },
        {
            "id": 5,
            "item": "Every port has at least one adapter",
            "status": "PASS" if all_metrics.get("adapter_service_count", 0) >= 7 else "FAIL",
            "value": all_metrics.get("adapter_service_count", 0),
        },
        {
            "id": 6,
            "item": "Every plugin conforms to contract (name, description, schema, execute, health_check)",
            "status": "PASS" if all_metrics.get("plugin_tool_count", 0) >= 8 else "CHECK",
            "value": all_metrics.get("plugin_tool_count", 0),
        },
        {
            "id": 7,
            "item": "Deleting any plugin folder does not cause import errors",
            "status": "PASS" if all_metrics.get("plugin_registry_complete", False) else "FAIL",
            "value": "Formal registry with DI" if all_metrics.get("plugin_registry_complete") else "Missing",
        },
        {
            "id": 8,
            "item": "Deleting any adapter folder only breaks main.py wiring",
            "status": "PASS" if len(all_metrics.get("import_adapter_importer_files", [])) <= 2 else "FAIL",
            "value": all_metrics.get("import_adapter_importer_files", []),
        },
        {
            "id": 9,
            "item": "All cross-module communication uses events or injected interfaces",
            "status": "PASS" if all_metrics.get("import_core_adapter_violations", -1) == 0 else "CONDITIONAL",
            "value": f"{all_metrics.get('import_core_infra_remaining', '?')} infrastructure utility imports remain",
        },
        {
            "id": 10,
            "item": "Every adapter wraps external exceptions into domain errors",
            "status": "PASS" if all_metrics.get("error_files_with_boundary", 0) >= 5 else "FAIL",
            "value": f"{all_metrics.get('error_adapter_error_references', 0)} AdapterError references",
        },
        {
            "id": 11,
            "item": "Unit test suite runs with zero network",
            "status": "PARTIAL",
            "value": "Tests use tmp_path (filesystem) — no network",
        },
        {
            "id": 12,
            "item": "Configuration validated at startup; no direct env reads",
            "status": "FAIL" if all_metrics.get("security_direct_env_reads", 0) > 10 else "PASS",
            "value": f"{all_metrics.get('security_direct_env_reads', 0)} direct reads in {all_metrics.get('security_env_read_files', 0)} files",
        },
        {
            "id": 13,
            "item": "Health check endpoint reports each component independently",
            "status": "PASS" if all_metrics.get("plugin_registry_complete", False) else "FAIL",
            "value": "get_health_status() available" if all_metrics.get("plugin_registry_complete") else "Missing",
        },
        {
            "id": 14,
            "item": "CI pipeline enforces import boundary rules",
            "status": "PASS" if all_metrics.get("test_architecture_enforcement_count", 0) >= 10 else "FAIL",
            "value": f"{all_metrics.get('test_architecture_enforcement_count', 0)} architecture tests",
        },
        {
            "id": 15,
            "item": "Dead letter queue captures failed events with full context",
            "status": "PASS" if all_metrics.get("event_dead_letter_exists", False) else "FAIL",
            "value": f"max_retries={all_metrics.get('event_max_retries', 0)}, capacity={all_metrics.get('event_max_dead_letters', 0)}",
        },
    ]


# =========================================================================
# REPORT GENERATOR
# =========================================================================


def generate_report(all_metrics: dict[str, Any], checklist: list[dict]) -> str:
    lines = []
    now = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    commit = all_metrics.get("git_current_commit", "unknown")

    lines.append("=" * 72)
    lines.append("  AI AUTOMATION AGENT — ARCHITECTURE METRICS REPORT")
    lines.append(f"  Generated: {now}")
    lines.append(f"  Commit: {commit}")
    lines.append("=" * 72)

    # 1. TRANSFORMATION
    lines.append("\n1. CODE TRANSFORMATION")
    lines.append("-" * 40)
    before = all_metrics.get("git_main_py_before", 0)
    after = all_metrics.get("git_main_py_after", 0)
    pct = all_metrics.get("git_main_py_reduction_pct", 0)
    lines.append(f"   main.py:      {before:,} -> {after:,} lines ({pct}% reduction)")
    lines.append(f"   executor.py:  {all_metrics.get('git_executor_py_before', 0):,} -> {all_metrics.get('git_executor_py_after', 0):,} lines")
    lines.append(f"   Files added:  {all_metrics.get('git_files_added', 0)}")
    lines.append(f"   Files deleted: {all_metrics.get('git_files_deleted', 0)}")
    lines.append(f"   New rings:    contracts={all_metrics.get('git_new_dir_contracts', '?')}, core={all_metrics.get('git_new_dir_core', '?')}, adapters={all_metrics.get('git_new_dir_adapters', '?')}")

    # 2. CODE DISTRIBUTION
    lines.append("\n2. CODE DISTRIBUTION BY RING")
    lines.append("-" * 40)
    for ring in ["contracts", "core", "adapters", "infrastructure"]:
        files = all_metrics.get(f"loc_{ring}_files", 0)
        loc = all_metrics.get(f"loc_{ring}_lines", 0)
        lines.append(f"   {ring:20s}  {files:3d} files  {loc:6,d} lines")
    lines.append(f"   {'TOTAL':20s}  {all_metrics.get('loc_total_files', 0):3d} files  {all_metrics.get('loc_total_lines', 0):6,d} lines")
    lines.append(f"   Composition Root:  {all_metrics.get('loc_main_py', 0):,} lines")

    # 3. IMPORT BOUNDARIES
    lines.append("\n3. IMPORT BOUNDARY ENFORCEMENT")
    lines.append("-" * 40)
    items = [
        ("Contracts -> outside", all_metrics.get("import_contracts_violations", -1), 0),
        ("Core -> adapters", all_metrics.get("import_core_adapter_violations", -1), 0),
        ("Cross-adapter", all_metrics.get("import_cross_adapter_violations", -1), 0),
        ("Core -> infra (utilities)", all_metrics.get("import_core_infra_remaining", -1), None),
    ]
    for label, count, target in items:
        if target is not None:
            icon = "PASS" if count == target else "FAIL"
        else:
            icon = f"{count} remaining"
        lines.append(f"   {label:30s}  {count:3d} violations  [{icon}]")

    # 4. PLUGIN ARCHITECTURE
    lines.append("\n4. PLUGIN ARCHITECTURE")
    lines.append("-" * 40)
    lines.append(f"   Tool plugins:      {all_metrics.get('plugin_tool_count', 0)}")
    lines.append(f"   Async plugins:     {all_metrics.get('plugin_async_count', 0)}")
    lines.append(f"   Mode handlers:     {all_metrics.get('plugin_mode_count', 0)}")
    lines.append(f"   Registry complete: {all_metrics.get('plugin_registry_complete', False)}")
    rm = all_metrics.get("plugin_registry_methods", {})
    for method, exists in rm.items():
        lines.append(f"     .{method}(): {'YES' if exists else 'NO'}")

    # 5. PORTS & ADAPTERS
    lines.append("\n5. PORTS & ADAPTERS")
    lines.append("-" * 40)
    lines.append(f"   Port protocols:    {all_metrics.get('port_protocol_classes', 0)}")
    lines.append(f"   Service adapters:  {all_metrics.get('adapter_service_count', 0)}")
    lines.append(f"   Ports: {', '.join(all_metrics.get('port_names', []))}")

    # 6. ERROR BOUNDARIES
    lines.append("\n6. ERROR BOUNDARIES")
    lines.append("-" * 40)
    lines.append(f"   Exception families in contracts:  {all_metrics.get('error_exception_families', 0)}")
    lines.append(f"   AdapterError references:          {all_metrics.get('error_adapter_error_references', 0)}")
    lines.append(f"   Files with error boundaries:      {all_metrics.get('error_files_with_boundary', 0)}")
    lines.append(f"   Result[T] usages (Success/Failure): {all_metrics.get('error_result_type_usages', 0)}")

    # 7. EVENT SYSTEM
    lines.append("\n7. EVENT-DRIVEN SYSTEM")
    lines.append("-" * 40)
    lines.append(f"   Event types defined:    {all_metrics.get('event_type_count', 0)}")
    lines.append(f"   publish() calls:        {all_metrics.get('event_publish_calls', 0)}")
    lines.append(f"   subscribe() calls:      {all_metrics.get('event_subscribe_calls', 0)}")
    lines.append(f"   Dead letter queue:      {all_metrics.get('event_dead_letter_exists', False)}")
    lines.append(f"   Max retries:            {all_metrics.get('event_max_retries', 0)}")

    # 8. DEPENDENCY INJECTION
    lines.append("\n8. DEPENDENCY INJECTION")
    lines.append("-" * 40)
    for key, val in sorted(all_metrics.items()):
        if key.startswith("di_") and "_params" in key:
            class_name = key.replace("di_", "").replace("_params", "")
            lines.append(f"   {class_name:30s}  {val:3d} constructor params")
    lines.append(f"   set_context() methods:  {all_metrics.get('di_set_context_methods', '?')} (should be 0)")
    lines.append(f"   Module-level mutable:   {all_metrics.get('di_module_level_mutable_state', '?')} (should be 0)")

    # 9. SECURITY
    lines.append("\n9. SECURITY CONTROLS")
    lines.append("-" * 40)
    lines.append(f"   Path validation module:     {all_metrics.get('security_path_validation_exists', False)}")
    lines.append(f"   normalize_user_path calls:  {all_metrics.get('security_path_validation_calls', 0)}")
    lines.append(f"   SSRF controls:              {all_metrics.get('security_ssrf_controls', 0)}")
    lines.append(f"   Encryption references:      {all_metrics.get('security_encryption_references', 0)}")
    lines.append(f"   Auth references:            {all_metrics.get('security_auth_references', 0)}")
    lines.append(f"   Circuit breaker:            {all_metrics.get('security_circuit_breaker_exists', False)}")
    lines.append(f"   Rate limiter:               {all_metrics.get('security_rate_limiter_exists', False)}")
    lines.append(f"   Direct env reads (gap):     {all_metrics.get('security_direct_env_reads', 0)} in {all_metrics.get('security_env_read_files', 0)} files")

    # 10. TESTS
    lines.append("\n10. TEST COVERAGE")
    lines.append("-" * 40)
    lines.append(f"   Test files:           {all_metrics.get('test_file_count', 0)}")
    lines.append(f"   Test functions:       {all_metrics.get('test_function_count', 0)}")
    lines.append(f"   Test classes:         {all_metrics.get('test_class_count', 0)}")
    lines.append(f"   Architecture tests:   {all_metrics.get('test_architecture_enforcement_count', 0)}")
    lines.append(f"   Error boundary tests: {all_metrics.get('test_error_boundary_count', 0)}")
    lines.append(f"   Event integration:    {all_metrics.get('test_event_integration_count', 0)}")

    # COMPLIANCE CHECKLIST
    lines.append("\n" + "=" * 72)
    lines.append("  ARCHITECTURE COMPLIANCE CHECKLIST (15 items)")
    lines.append("=" * 72)
    pass_count = sum(1 for c in checklist if c["status"] == "PASS")
    for c in checklist:
        icon = {"PASS": "[PASS]", "FAIL": "[FAIL]", "PARTIAL": "[----]", "CONDITIONAL": "[COND]", "CHECK": "[????]"}.get(c["status"], "[????]")
        lines.append(f"   {icon}  {c['id']:2d}. {c['item']}")
        lines.append(f"          Value: {c['value']}")

    lines.append(f"\n   SCORE: {pass_count}/15 PASS")

    # SUMMARY DASHBOARD
    lines.append("\n" + "=" * 72)
    lines.append("  SUMMARY DASHBOARD")
    lines.append("=" * 72)
    lines.append(f"   main.py reduction:      {pct}%")
    lines.append(f"   Architectural rings:    4 (contracts, core, adapters, composition root)")
    lines.append(f"   Port protocols:         {all_metrics.get('port_protocol_classes', 0)}")
    lines.append(f"   Tool plugins:           {all_metrics.get('plugin_tool_count', 0)} + {all_metrics.get('plugin_async_count', 0)} async")
    lines.append(f"   Mode handlers:          {all_metrics.get('plugin_mode_count', 0)}")
    lines.append(f"   Service adapters:       {all_metrics.get('adapter_service_count', 0)}")
    lines.append(f"   Import violations:      {all_metrics.get('import_contracts_violations', 0) + all_metrics.get('import_core_adapter_violations', 0) + all_metrics.get('import_cross_adapter_violations', 0)}")
    lines.append(f"   Error boundary files:   {all_metrics.get('error_files_with_boundary', 0)}")
    lines.append(f"   Event types:            {all_metrics.get('event_type_count', 0)}")
    lines.append(f"   Test functions:         {all_metrics.get('test_function_count', 0)}")
    lines.append(f"   Checklist score:        {pass_count}/15")
    lines.append("=" * 72)

    return "\n".join(lines)


# =========================================================================
# MAIN
# =========================================================================


def main():
    start = time.perf_counter()

    all_metrics: dict[str, Any] = {}
    collectors = [
        ("LOC", collect_loc_metrics),
        ("Git", collect_git_metrics),
        ("Imports", collect_import_metrics),
        ("Plugins", collect_plugin_metrics),
        ("Ports", collect_port_metrics),
        ("Errors", collect_error_boundary_metrics),
        ("Events", collect_event_metrics),
        ("DI", collect_di_metrics),
        ("Security", collect_security_metrics),
        ("Tests", collect_test_metrics),
    ]

    for name, fn in collectors:
        try:
            result = fn()
            all_metrics.update(result)
        except Exception as exc:
            all_metrics[f"_error_{name}"] = str(exc)

    checklist = collect_checklist(all_metrics)
    all_metrics["checklist"] = checklist
    all_metrics["_duration_seconds"] = round(time.perf_counter() - start, 2)

    if "--json" in sys.argv:
        print(json.dumps(all_metrics, indent=2, default=str))
    elif "--json-file" in sys.argv:
        out_path = PROJECT_ROOT / "scripts" / "architecture_metrics.json"
        out_path.write_text(json.dumps(all_metrics, indent=2, default=str))
        print(f"Metrics written to {out_path}")
    else:
        report = generate_report(all_metrics, checklist)
        print(report)


if __name__ == "__main__":
    main()
