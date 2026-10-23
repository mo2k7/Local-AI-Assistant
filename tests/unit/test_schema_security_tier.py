"""Tests for the ``security.tier`` field in every tool schema.

Enforces spec §7.3: every tool schema under ``schemas/*.json`` carries a
``security`` block with a valid ``tier`` string and — where declared — a
well-formed ``upgrade_when`` object. Specific tiers are asserted for the
tools whose mapping is nailed down in spec §7.2.

``request_permission.json`` and ``grant_folder_access.json`` are excluded
from the per-schema tier check because they are meta-tools: the former is
the attestation itself and the latter is the iOS permission gateway.
"""

from __future__ import annotations
import json
from pathlib import Path
import pytest

SCHEMAS_DIR = Path(__file__).resolve().parent.parent.parent / "schemas"
META_SCHEMAS = {"request_permission", "grant_folder_access"}
VALID_TIERS = {"T0", "T1", "T2", "T3", "T4", "t0", "t1", "t2", "t3", "t4"}


def _all_schema_files() -> list[Path]:
    return sorted(SCHEMAS_DIR.glob("*.json"))


def _load(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def _schema_id(path: Path) -> str:
    return path.stem


@pytest.fixture(scope="module")
def schemas() -> list[Path]:
    files = _all_schema_files()
    assert files, f"No schemas found under {SCHEMAS_DIR}"
    return files


class TestEverySchemaDeclaresSecurityTier:
    def test_schemas_directory_exists(self) -> None:
        assert SCHEMAS_DIR.is_dir(), f"Schemas directory missing: {SCHEMAS_DIR}"

    @pytest.mark.parametrize("schema_path", _all_schema_files(), ids=lambda p: p.name)
    def test_tool_schema_has_security_tier(self, schema_path: Path) -> None:
        name = _schema_id(schema_path)
        if name in META_SCHEMAS:
            pytest.skip(f"{name}.json is a meta-schema; tier omitted by design")
        schema = _load(schema_path)
        assert "security" in schema, f"{name}.json is missing the 'security' block (spec §7.3)"
        security = schema["security"]
        assert isinstance(security, dict), f"{name}.json has non-object 'security' field"
        assert "tier" in security, f"{name}.json 'security' block is missing 'tier'"
        tier = security["tier"]
        assert isinstance(tier, str) and tier in VALID_TIERS, (
            f"{name}.json 'security.tier' is invalid: {tier!r}. Must be one of {sorted(VALID_TIERS)}"
        )

    @pytest.mark.parametrize("schema_path", _all_schema_files(), ids=lambda p: p.name)
    def test_upgrade_when_is_valid_object_when_present(self, schema_path: Path) -> None:
        name = _schema_id(schema_path)
        if name in META_SCHEMAS:
            pytest.skip(f"{name}.json is a meta-schema")
        schema = _load(schema_path)
        security = schema.get("security", {})
        upgrade = security.get("upgrade_when")
        if upgrade is None:
            return
        assert isinstance(upgrade, dict), f"{name}.json 'security.upgrade_when' must be an object"
        if "bulk_threshold" in upgrade:
            assert isinstance(upgrade["bulk_threshold"], int)
            assert upgrade["bulk_threshold"] > 0
        if "irreversible_actions" in upgrade:
            assert isinstance(upgrade["irreversible_actions"], list)
            assert all((isinstance(x, str) for x in upgrade["irreversible_actions"]))
        if "path_patterns" in upgrade:
            assert isinstance(upgrade["path_patterns"], dict)
            sensitive = upgrade["path_patterns"].get("sensitive")
            if sensitive is not None:
                assert isinstance(sensitive, list)
                assert all((isinstance(x, str) for x in sensitive))


class TestSpecificTiers:
    """Assert the nailed-down mappings from spec §7.2."""

    def _tier(self, filename: str) -> str:
        schema = _load(SCHEMAS_DIR / filename)
        return schema["security"]["tier"].upper()

    def test_read_screen_is_T3(self) -> None:
        assert self._tier("read_screen.json") == "T3"

    def test_browse_web_is_T0(self) -> None:
        assert self._tier("browse_web.json") == "T0"


class TestFilesActionTiers:
    def test_files_action_tiers(self):
        security = _load(SCHEMAS_DIR / "files.json")["security"]
        assert security["action_tiers"]["apply"] == "T3"
        for action in ("find", "read", "info", "propose"):
            assert security["action_tiers"][action] == "T0"
        for action in ("create_folder", "rename", "copy", "undo"):
            assert security["action_tiers"][action] == "T1"

    def test_files_has_sensitive_patterns(self):
        patterns = _load(SCHEMAS_DIR / "files.json")["security"]["upgrade_when"]["path_patterns"][
            "sensitive"
        ]
        assert "id_rsa" in patterns and any(("keychain" in p for p in patterns))
