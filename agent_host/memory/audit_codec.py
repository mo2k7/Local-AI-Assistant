"""Versioned audit records shared by the writer and the non-mutating export CLI.

Legacy SHA chains are checked only to migrate/read their historical bytes. They
are not authenticated history. Every new record has a full, purpose-keyed HMAC.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import re
from collections.abc import Iterator
from dataclasses import dataclass
from typing import Any, BinaryIO

from agent_host.contracts.types.errors import AuditLogError
from .crypto import CryptoBox

AUDIT_AAD = b"audit-log-entry:v2"
LEGACY_AAD = b"audit-log-entry"
SEALED_FORMAT = "audit-sealed-v2"
INTEGRITY_VERSION = "hmac-sha256-chain-v2"
LEGACY_VERSION = "sha256-chain-v1"
MAX_RECORD_BYTES = 1024 * 1024
_TAG = re.compile(r"[0-9a-f]{64}\Z")


def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate audit field")
        result[key] = value
    return result


def _invalid_constant(value: str) -> Any:
    raise ValueError("Non-finite audit number")


def _object(text: str) -> dict[str, Any]:
    value = json.loads(text, object_pairs_hook=_unique_object, parse_constant=_invalid_constant)
    if not isinstance(value, dict):
        raise ValueError("Audit record must be an object")
    return value


def decode_record(
    line: str, *, current_box: CryptoBox, legacy_box: CryptoBox,
) -> tuple[dict[str, Any], str]:
    """Decode a known envelope only; ciphertext never falls back to plaintext."""
    envelope = _object(line)
    if envelope.get("format") == SEALED_FORMAT:
        if set(envelope) != {"format", "nonce", "ciphertext"}:
            raise ValueError("Invalid audit envelope")
        return _object(current_box.decrypt_text(line, AUDIT_AAD)), "sealed-v2"
    if set(envelope) == {"nonce", "ciphertext"}:
        return _object(legacy_box.decrypt_text(line, LEGACY_AAD)), "sealed-v1"
    if set(envelope) != {"timestamp", "event", "data", "integrity"}:
        raise ValueError("Invalid audit fields")
    integrity = envelope.get("integrity")
    version = integrity.get("version") if isinstance(integrity, dict) else None
    return envelope, "plain-v2" if version == INTEGRITY_VERSION else "plain-v1"


def encode_record(event: dict[str, Any], box: CryptoBox | None) -> bytes:
    text = json.dumps(event, allow_nan=False)
    if box is not None:
        envelope = json.loads(box.encrypt_text(text, AUDIT_AAD))
        text = json.dumps({"format": SEALED_FORMAT, **envelope})
    encoded = (text + "\n").encode("utf-8")
    if len(encoded) > MAX_RECORD_BYTES:
        raise AuditLogError("Audit record exceeds the size limit.")
    return encoded


def entry_tag(event: dict[str, Any], previous: str, key: bytes | None) -> str:
    payload = (previous + "|" + json.dumps(event, sort_keys=True, allow_nan=False)).encode("utf-8")
    return (hashlib.sha256(payload).hexdigest() if key is None
            else hmac.digest(key, payload, "sha256").hex())


def signed_event(event: dict[str, Any], previous: str, key: bytes) -> dict[str, Any]:
    return {**event, "integrity": {
        "version": INTEGRITY_VERSION, "prev_hash": previous,
        "entry_hash": entry_tag(event, previous, key),
    }}


def raw_records(stream: BinaryIO) -> Iterator[tuple[int, bytes]]:
    """A damaged file cannot cause an unbounded readline or a partial append."""
    index = 0
    while raw := stream.readline(MAX_RECORD_BYTES + 1):
        index += 1
        if len(raw) > MAX_RECORD_BYTES:
            raise AuditLogError(f"Oversized audit record at line {index}.")
        if not raw.endswith(b"\n"):
            raise AuditLogError(f"Incomplete audit record at line {index}.")
        yield index, raw


@dataclass(frozen=True)
class AuditScan:
    count: int = 0
    tail: str = ""
    encoding: str | None = None
    source_digest: str = ""
    source_bytes: int = 0
    known_tail_seen: bool = False


def scan_records(
    stream: BinaryIO, *, current_box: CryptoBox, legacy_box: CryptoBox,
    chain_key: bytes, known_tail: str = "",
) -> AuditScan:
    """Account for every record and reject mixed formats or unauthenticated fields."""
    previous, encoding = "", None
    count, size = 0, 0
    digest = hashlib.sha256()
    known_seen = not known_tail
    for index, raw in raw_records(stream):
        digest.update(raw)
        size += len(raw)
        if not raw.strip():
            continue
        try:
            event, record_encoding = decode_record(
                raw.decode("utf-8"), current_box=current_box, legacy_box=legacy_box,
            )
            if set(event) != {"timestamp", "event", "data", "integrity"}:
                raise ValueError("Invalid fields")
            if (not isinstance(event["timestamp"], str) or not isinstance(event["event"], str)
                    or not isinstance(event["data"], dict)):
                raise ValueError("Invalid payload")
            integrity = event["integrity"]
            if not isinstance(integrity, dict) or set(integrity) != {
                "version", "prev_hash", "entry_hash",
            }:
                raise ValueError("Invalid integrity fields")
            version = INTEGRITY_VERSION if record_encoding.endswith("v2") else LEGACY_VERSION
            if integrity["version"] != version:
                raise ValueError("Invalid version")
            if encoding is not None and encoding != record_encoding:
                raise ValueError("Mixed formats")
            tag = integrity["entry_hash"]
            if not isinstance(tag, str) or _TAG.fullmatch(tag) is None:
                raise ValueError("Invalid tag")
            body = {key: value for key, value in event.items() if key != "integrity"}
            expected = entry_tag(body, previous, chain_key if version == INTEGRITY_VERSION else None)
            if integrity["prev_hash"] != previous or not hmac.compare_digest(tag, expected):
                raise AuditLogError(f"Audit hash-chain mismatch at event #{index}.")
            previous, encoding = expected, record_encoding
            known_seen = known_seen or (bool(known_tail) and hmac.compare_digest(tag, known_tail))
            count += 1
        except AuditLogError:
            raise
        except Exception:
            # Parser/decryptor exceptions may contain sensitive record bytes.
            raise AuditLogError(f"Unreadable audit record at line {index}.") from None
    return AuditScan(count, previous, encoding, "sha256:" + digest.hexdigest()[:32], size, known_seen)
