"""Tests for ``schemas/request_permission.json``.

Spec §5.5 requires that LLM-authored attestation reasons pass JSON Schema
validation. This suite verifies:

- The schema loads as valid JSON Schema draft-07.
- A fully-populated reason dict validates cleanly.
- Each of the schema's constraints (purpose/consequence/action length,
  tool enum, scope enum, required fields) rejects the matching malformed
  input.
"""

from __future__ import annotations

import copy
import json
from pathlib import Path

import pytest

jsonschema = pytest.importorskip("jsonschema")
from jsonschema import Draft7Validator, ValidationError  # noqa: E402


SCHEMA_PATH = (
    Path(__file__).resolve().parent.parent.parent
    / "schemas"
    / "request_permission.json"
)


@pytest.fixture(scope="module")
def schema() -> dict:
    with SCHEMA_PATH.open("r", encoding="utf-8") as f:
        return json.load(f)


@pytest.fixture(scope="module")
def validator(schema: dict) -> Draft7Validator:
    # Check the meta-schema first — catches malformed schema definitions.
    Draft7Validator.check_schema(schema)
    return Draft7Validator(schema)


@pytest.fixture
def valid_reason() -> dict:
    return {
        "tool": "apply_ops",
        "action": "Delete",
        "resource": {
            "kind": "filePath",
            "value": "/Users/me/Desktop/old_plan.pdf",
        },
        "purpose": (
            "The user asked to clear last month's outdated drafts; "
            "removing this file matches that request."
        ),
        "consequence": "The draft will stay on the desktop.",
        "scope": "single",
    }


class TestSchemaLoads:

    def test_schema_file_exists(self) -> None:
        assert SCHEMA_PATH.exists()

    def test_schema_is_valid_draft7(self, schema: dict) -> None:
        # Raises if malformed.
        Draft7Validator.check_schema(schema)

    def test_schema_lists_required_fields(self, schema: dict) -> None:
        required = schema["required"]
        for key in ("tool", "action", "resource", "purpose", "consequence", "scope"):
            assert key in required, f"{key} must be required"


class TestValidReason:

    def test_fully_populated_reason_validates(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        errors = list(validator.iter_errors(valid_reason))
        assert errors == [], f"Unexpected validation errors: {errors}"

    @pytest.mark.parametrize(
        "tool",
        [
            "search_files",
            "read_document",
            "browse_web",
            "read_screen",
            "apply_ops",
            "open_item",
            "create_dir",
            "gen_image",
            "manage_notes",
            "metadata",
            "plan_ops",
            "planner",
            "computer_use",
        ],
    )
    def test_each_canonical_tool_is_accepted(
        self, validator: Draft7Validator, valid_reason: dict, tool: str
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["tool"] = tool
        errors = list(validator.iter_errors(reason))
        assert errors == [], f"Tool {tool} should validate, got: {errors}"

    @pytest.mark.parametrize(
        "scope", ["single", "session", "remember", "resource"]
    )
    def test_each_scope_is_accepted(
        self, validator: Draft7Validator, valid_reason: dict, scope: str
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["scope"] = scope
        assert validator.is_valid(reason)


class TestInvalidReason:

    def test_blank_purpose_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["purpose"] = ""
        assert not validator.is_valid(reason)

    def test_too_short_purpose_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["purpose"] = "short"  # well under 20 chars
        assert not validator.is_valid(reason)

    def test_too_short_consequence_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["consequence"] = "no"  # under 10 chars
        assert not validator.is_valid(reason)

    def test_too_long_consequence_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["consequence"] = "x" * 400  # over 300 chars
        assert not validator.is_valid(reason)

    def test_too_short_action_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["action"] = "Go"  # 2 chars, minimum is 3
        assert not validator.is_valid(reason)

    def test_too_long_action_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["action"] = "A" * 50  # over 40 chars
        assert not validator.is_valid(reason)

    def test_invalid_tool_name_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["tool"] = "magic_eight_ball"
        assert not validator.is_valid(reason)

    def test_invalid_scope_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["scope"] = "forever_and_ever"
        assert not validator.is_valid(reason)

    def test_missing_required_field_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        for missing in ("tool", "action", "resource", "purpose", "consequence", "scope"):
            reason = copy.deepcopy(valid_reason)
            reason.pop(missing)
            assert not validator.is_valid(reason), (
                f"Reason missing {missing} should be invalid"
            )

    def test_resource_missing_kind_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["resource"] = {"value": "/tmp/x"}
        assert not validator.is_valid(reason)

    def test_resource_invalid_kind_rejected(
        self, validator: Draft7Validator, valid_reason: dict
    ) -> None:
        reason = copy.deepcopy(valid_reason)
        reason["resource"] = {"kind": "unknown_kind", "value": "/tmp/x"}
        assert not validator.is_valid(reason)
