"""D-01/A-12: asserted trust is explicit and replaceable, never a truthy claim."""

import json
from dataclasses import FrozenInstanceError

import pytest

from agent_host.adapters.ipc.owner_auth_asserted import AssertedOwnerAuth
from agent_host.composition import build_owner_auth_verifier
from agent_host.contracts.ports.owner_auth import (
    OwnerAuthClaim,
    OwnerAuthResult,
    owner_auth_error_reason,
    verify_asserted_claim,
)

CLAIMS = [(True, "verified"), (None, "absent"), (False, "absent"), ("true", "invalid"),
          (1, "invalid"), (1.0, "invalid"), ({}, "invalid"), ([True], "invalid")]


@pytest.mark.parametrize("claim,state", CLAIMS)
def test_only_literal_true_verifies(claim, state):
    result = verify_asserted_claim(claim)
    assert result.state == state
    assert result.mode == "asserted"
    assert result.verified is (claim is True)


@pytest.mark.parametrize("claim,state", CLAIMS)
def test_asserted_adapter_mode_and_delegation(claim, state):
    adapter = AssertedOwnerAuth()
    assert adapter.mode == "asserted"
    offered = OwnerAuthClaim("connection", claim)
    assert adapter.verify("tool.confirm", {}, offered) == verify_asserted_claim(claim)


@pytest.mark.parametrize("state,reason", [("verified", None), ("absent", "owner_auth_required"),
                                        ("invalid", "owner_auth_invalid")])
def test_error_reason_mapping(state, reason):
    assert owner_auth_error_reason(OwnerAuthResult(state, "asserted")) == reason


def test_claim_from_params():
    claim = OwnerAuthClaim.from_params("c1", {"owner_authenticated": "true", "owner_auth": {"v": 1}})
    assert claim == OwnerAuthClaim("c1", "true", {"v": 1})
    assert verify_asserted_claim(claim.asserted).state == "invalid"
    assert OwnerAuthClaim.from_params("c2", {}) == OwnerAuthClaim("c2", None)
    with pytest.raises(FrozenInstanceError):
        claim.connection_id = "another-client"


@pytest.mark.parametrize("envelope", [None, "signed", 1, True, []])
def test_non_object_envelope_is_absent(envelope):
    assert OwnerAuthClaim.from_params("c1", {"owner_auth": envelope}).envelope is None


def test_error_reason_prefers_result_reason():
    assert owner_auth_error_reason(OwnerAuthResult("invalid", "signed", reason="expired")) == "expired"
    assert owner_auth_error_reason(OwnerAuthResult("absent", "signed", reason="busy")) == "busy"
    assert owner_auth_error_reason(OwnerAuthResult("verified", "signed", reason="expired")) is None


@pytest.mark.parametrize("state", ["verified", "absent", "invalid"])
def test_audit_fields_have_no_claim_content(state):
    result = OwnerAuthResult(state, "signed", detail="PRIVATE_CLAIM", key_fp="sha256:" + "a" * 32,
                             message="PRIVATE_MESSAGE", reason="owner_auth_invalid")
    expected = {"owner_authenticated": state == "verified",
                "owner_auth_via": "signed" if state == "verified" else None,
                "owner_key_fp": "sha256:" + "a" * 32 if state == "verified" else None}
    assert result.audit_fields() == expected
    assert "PRIVATE" not in json.dumps(result.audit_fields())
    with pytest.raises(FrozenInstanceError):
        result.state = "verified"


def test_composition_builds_the_current_asserted_verifier():
    verifier = build_owner_auth_verifier()
    assert isinstance(verifier, AssertedOwnerAuth)
    assert verifier.mode == "asserted"
