"""Strict cross-language owner-signature canonical bytes (no live keys)."""
import hashlib
import json
from pathlib import Path

import pytest

from agent_host.contracts.types.owner_auth_canonical import (
    EXCLUDED_PARAM_KEYS, CanonicalError, canonical_json, params_sha256, signing_payload,
)

FIXTURE = Path(__file__).parents[1] / 'fixtures/owner_auth/vectors.json'


def test_vectors_match():
    for case in json.loads(FIXTURE.read_text())['canonical']:
        data = canonical_json(json.loads(case['input_json']))
        assert data.hex() == case['canonical_utf8_hex'], case['name']
        assert hashlib.sha256(data).hexdigest() == case['sha256']


def test_rejected_vectors_raise():
    for case in json.loads(FIXTURE.read_text())['rejected']:
        with pytest.raises((CanonicalError, ValueError)):
            canonical_json(json.loads(case['input_json']))


def test_params_digest_drops_exactly_excluded_keys():
    assert EXCLUDED_PARAM_KEYS == {'correlation_id', 'owner_auth', 'owner_authenticated',
                                   'previous_owner_auth'}
    p = {'approval_id': 'a', 'allow': True}
    assert params_sha256(p) == params_sha256(dict(p, owner_authenticated=True,
                                                       correlation_id='trace', owner_auth={}))
    assert params_sha256(p) != params_sha256(dict(p, new_field='must be signed'))
    for case in json.loads(FIXTURE.read_text())['params']:
        assert params_sha256(json.loads(case['params_json'])) == case['params_sha256']


def test_payload_vectors_match():
    for case in json.loads(FIXTURE.read_text())['payloads']:
        assert signing_payload(method=case['method'], params_digest=params_sha256(
            json.loads(case['params_json'])), nonce=case['nonce'],
            issued_at_ms=case['issued_at_ms']).decode() == case['payload_utf8']


def test_bool_is_not_int_and_unicode_is_not_normalized():
    assert canonical_json(True) != canonical_json(1)
    assert params_sha256({'name': 'Cafe\u0301'}) != params_sha256({'name': 'Caf\u00e9'})


@pytest.mark.parametrize('value', [float('nan'), float('inf'), 1.0, 1e3, 2**53, -(2**53),
                                  {'Bad': 1}, {'_bad': 1}, {'é': 1}, '\ud800', (), b'x',
                                  [None] * 1001, {f'k{i}': i for i in range(65)}, 'x'*65537])
def test_invalid_values_fail_closed(value):
    with pytest.raises(CanonicalError):
        canonical_json(value)


def test_signature_vectors_verify():
    import base64
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    v = json.loads(FIXTURE.read_text())
    public = serialization.load_der_public_key(base64.b64decode(v['signatures']['public_key_spki_b64']))
    payloads = {p['name']: p['payload_utf8'].encode() for p in v['payloads']}
    for case in v['signatures']['cases']:
        data = payloads[case['payload_name']]
        if case.get('tamper_payload'):
            data += b'!'
        try:
            public.verify(base64.b64decode(case['sig_der_b64']), data, ec.ECDSA(hashes.SHA256()))
            valid = True
        except (InvalidSignature, ValueError):
            valid = False
        assert valid == case['valid'], case['name']
