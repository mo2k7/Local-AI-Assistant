"""The public audit digest format (H5), distinct from internal full HMAC tags."""

import hashlib


def audit_digest(value: bytes) -> str:
    """Keep 128 bits of a SHA-256 digest without triggering secret redaction."""
    return "sha256:" + hashlib.sha256(value).hexdigest()[:32]
