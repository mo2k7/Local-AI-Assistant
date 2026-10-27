"""JSONL audit logging for tracking agent operations.

This module provides audit logging functionality that records all
tool calls, errors, and validation failures to a JSONL file for
debugging, compliance, and security review purposes.

New records are AES-256-GCM encrypted and HMAC-chained using separate Keychain-
derived purpose keys. Only ``AI_AGENT_AUDIT_ENCRYPT=0`` opts out of encryption;
keyed integrity remains mandatory. Legacy segments are archived, never rewritten.
"""

import json
import logging
import os
import fcntl
import re
import shutil
import stat
import threading
import time
import uuid
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from enum import Enum
from pathlib import Path
from typing import Any, Dict, Optional

from agent_host.contracts.ports.clock import Clock
from agent_host.contracts.types.audit import audit_digest
from agent_host.contracts.types.errors import AuditLogError  # noqa: F401
from agent_host.memory.audit_codec import (
    AUDIT_AAD, INTEGRITY_VERSION, AuditScan, decode_record, encode_record,
    raw_records, scan_records, signed_event,
)
from agent_host.memory.crypto import CryptoBox
from agent_host.memory.clock import SystemClock
from agent_host.memory.private_files import open_directory, storage_path
from agent_host.memory.purpose_keys import derive_purpose_key
from agent_host.redaction import redact_value

logger = logging.getLogger(__name__)


class EventType(str, Enum):
    """Types of events that can be logged."""

    TOOL_CALL = "TOOL_CALL"
    ERROR = "ERROR"
    VALIDATION_FAIL = "VALIDATION_FAIL"
    API_REQUEST = "API_REQUEST"
    API_RESPONSE = "API_RESPONSE"
    TOOL_RESULT = "TOOL_RESULT"
    STARTUP = "STARTUP"
    SHUTDOWN = "SHUTDOWN"

    # Siri Phase 1 — Permission attestation lifecycle (spec §5.8, §7.6).
    # Written by PermissionBroker + GrantStore on the iOS side via the
    # shared audit channel.  The Python backend consumes these for the
    # encrypted audit chain and for unit-test invariants (see
    # tests/unit/test_permission_attestation_audit.py).
    PERMISSION_REQUESTED = "PERMISSION_REQUESTED"
    PERMISSION_GRANTED = "PERMISSION_GRANTED"
    PERMISSION_DENIED = "PERMISSION_DENIED"
    GRANT_CONSUMED = "GRANT_CONSUMED"
    GRANT_EXPIRED = "GRANT_EXPIRED"
    POLICY_VIOLATION_BYPASS_ATTEMPT = "POLICY_VIOLATION_BYPASS_ATTEMPT"

    # Computer-Use (Plan 2) — every dispatched on-screen action is recorded
    # to the encrypted audit chain via the session's audit callback.
    COMPUTER_ACTION = "computer_action"

    def __str__(self) -> str:
        return self.value


def _audit_text(value: Any, label: str) -> dict[str, Any]:
    text = value if isinstance(value, str) else json.dumps(value, ensure_ascii=True, sort_keys=True)
    return {f"{label}_sha256": audit_digest(text.encode("utf-8", errors="surrogatepass")),
            f"{label}_chars": len(text)}


def _audit_arguments(tool_name: Any, arguments: Any) -> Any:
    """Shell commands/batches/search text become hashes and lengths, including
    malformed arguments rejected by the schema. Never change the caller's object."""
    if tool_name == "search_past_chats":
        # Projects (Session 4): the query is derived from chat text, which never reaches the audit.
        if not isinstance(arguments, dict):
            return _audit_text(arguments, "arguments")
        past: dict[str, Any] = {}
        if "limit" in arguments:
            limit = arguments["limit"]
            past.update({"limit": limit} if type(limit) is int and 1 <= limit <= 8 else _audit_text(limit, "limit"))
        if "query" in arguments:
            past.update(_audit_text(arguments["query"], "query"))
        for key in sorted(set(arguments) - {"limit", "query"}):
            past.update(_audit_text(arguments[key], "unknown_field"))
        return past
    if tool_name != "shell":
        return arguments
    if not isinstance(arguments, dict):
        return _audit_text(arguments, "arguments")
    safe: dict[str, Any] = {}
    integer_fields = {
        "timeout_s": (1, 1800), "offset_line": (0, None), "max_lines": (1, 2000),
        "ready_timeout_s": (1, 120), "tail_lines": (1, 500), "since_offset": (0, None),
    }
    for key, (minimum, maximum) in integer_fields.items():
        if key in arguments:
            value = arguments[key]
            if type(value) is int and value >= minimum and (maximum is None or value <= maximum):
                safe[key] = value
            else:
                safe.update(_audit_text(value, key))
    if "action" in arguments:
        action = arguments["action"]
        if isinstance(action, str) and action in {"run", "run_many", "output", "jobs", "stop", "logs"}:
            safe["action"] = action
        else:
            safe.update(_audit_text(action, "action"))
    if "background" in arguments:
        if type(arguments["background"]) is bool:
            safe["background"] = arguments["background"]
        else:
            safe.update(_audit_text(arguments["background"], "background"))
    text_fields = ("command", "grep", "ready_pattern", "run_id", "job_id")
    for key in text_fields:
        if key in arguments:
            safe.update(_audit_text(arguments[key], key))
    if "commands" in arguments:
        commands = arguments["commands"]
        if isinstance(commands, list):
            safe["commands"] = [_audit_text(command, "command") for command in commands]
        else:
            safe.update(_audit_text(commands, "commands"))
    # Validation failures reach the audit sink too. Even an unknown field's name
    # can contain user text, so retain neither its name nor its value in clear.
    known = {*integer_fields, *text_fields, "action", "background", "commands"}
    extra = {key: value for key, value in arguments.items() if key not in known}
    if extra:
        safe.update(_audit_text(extra, "extra_arguments"))
    return safe


class AuditLogger:
    """JSONL audit logger for agent operations.
    
    Records events to a JSONL (JSON Lines) file where each line is
    a complete JSON object. This format is ideal for append-only logs
    and easy parsing.
    
    Attributes:
        log_path: Path to the JSONL audit log file.
    
    Example:
        >>> logger = AuditLogger(Path("~/.local/share/ai-agent/audit.log"))
        >>> logger.log_event(EventType.TOOL_CALL, {"tool": "files", "args": {}})
    """
    
    _AUDIT_AAD = AUDIT_AAD
    _INTEGRITY_VERSION = INTEGRITY_VERSION
    _LOCK_TIMEOUT_MS = 2000

    def __init__(
        self, log_path: Path, *, encrypt: bool | None = None, clock: Clock | None = None,
    ) -> None:
        """Acquire keys before touching disk; validate or migrate the active chain."""
        from agent_host.memory.keychain import get_or_create_master_key

        master = get_or_create_master_key()
        self._read_box = CryptoBox(derive_purpose_key(master.raw, "audit-log"))
        self._legacy_box = CryptoBox(master.raw)
        self._chain_key = derive_purpose_key(master.raw, "audit-chain")
        self._clock = clock or SystemClock()
        if encrypt is None:
            encrypt = os.environ.get("AI_AGENT_AUDIT_ENCRYPT", "").strip() != "0"
        self._crypto_box = self._read_box if encrypt else None
        self.log_path = storage_path(log_path)
        self._archive_path = re.fullmatch(
            r".+\.[0-9a-f]+-[0-9a-f]+\.\d{8}_\d{6}-[0-9a-f]{32}\.jsonl", self.log_path.name,
        ) is not None
        self._write_lock = threading.RLock()
        self._directory_fd: int | None = None
        self._fingerprint: tuple[int, ...] | None = None
        self._identity: tuple[int, int] | None = None
        self._last_entry_hash = ""
        self._scan = AuditScan()
        self._read_only = self._archive_path
        with self._locked(create=True) as directory:
            self._refresh(directory, startup=True)
            if not self._read_only:
                self.rotate_log()
                retention_days = self._resolve_retention_days()
                if retention_days > 0:
                    self.prune_older_than(days=retention_days)
    
    def log_event(
        self,
        event_type: EventType | str,
        data: Dict[str, Any],
        timestamp: Optional[datetime] = None,
    ) -> None:
        """Append an event to the audit log.
        
        Writes a single JSON object as a line in the JSONL file.
        Each event includes a timestamp, event type, and associated data.
        
        Args:
            event_type: Type of event (EventType enum or string).
            data: Dictionary of event data to log.
            timestamp: Optional timestamp (defaults to current UTC time).
        
        Raises:
            AuditLogError: If writing to the log file fails.
        
        Example:
            >>> logger.log_event(
            ...     EventType.TOOL_CALL,
            ...     {"tool": "files", "args": {"action": "find", "query": "python"}}
            ... )
        """
        if not isinstance(event_type, str) or not isinstance(data, dict):
            raise AuditLogError("Audit events require a string type and an object payload.")
        if timestamp is not None and not isinstance(timestamp, datetime):
            raise AuditLogError("Audit event timestamp is invalid.")
        if timestamp is None:
            timestamp = self._now()
        
        # Convert EventType enum to string
        event_type_str = str(event_type) if isinstance(event_type, EventType) else event_type
        
        event = {
            "timestamp": timestamp.isoformat(),
            "event": event_type_str,
            "data": redact_value(data),
        }
        try:
            # Normalize supported values once so the hash covers the exact JSON
            # representation that a verifier reads, not a Python-only object.
            event = json.loads(json.dumps(event, default=self._json_serializer, allow_nan=False))
            with self._locked() as directory:
                self._refresh(directory)
                event = signed_event(event, self._last_entry_hash, self._chain_key)
                self._append(directory, encode_record(event, self._crypto_box), event)
        except AuditLogError:
            raise
        except Exception:
            raise AuditLogError("Failed to serialize or persist audit event.") from None
        
        logger.debug(f"Logged event: {event_type_str}")
    
    def log_tool_call(
        self,
        tool_name: str,
        arguments: Dict[str, Any],
        user_prompt: Optional[str] = None,
        validated: bool = True,
    ) -> None:
        """Log a tool call event.
        
        Convenience method for logging TOOL_CALL events with
        commonly needed fields.
        
        Args:
            tool_name: Name of the tool being called.
            arguments: Arguments passed to the tool.
            user_prompt: Optional original user prompt.
            validated: Whether the arguments were validated.
        
        Example:
            >>> logger.log_tool_call(
            ...     "files",
            ...     {"action": "find", "query": "python"},
            ...     user_prompt="Find my Python files"
            ... )
        """
        data: Dict[str, Any] = {
            "tool": tool_name,
            "arguments": _audit_arguments(tool_name, arguments),
            "validated": validated,
        }
        if user_prompt is not None:
            data["prompt"] = user_prompt
        
        self.log_event(EventType.TOOL_CALL, data)
    
    def log_error(
        self,
        error_type: str,
        message: str,
        details: Optional[Dict[str, Any]] = None,
    ) -> None:
        """Log an error event.
        
        Convenience method for logging ERROR events.
        
        Args:
            error_type: Type/category of the error.
            message: Error message.
            details: Optional additional error details.
        
        Example:
            >>> logger.log_error(
            ...     "API_ERROR",
            ...     "Rate limit exceeded",
            ...     {"status_code": 429}
            ... )
        """
        data: Dict[str, Any] = {
            "error_type": error_type,
            "message": message,
        }
        if details is not None and details.get("tool") == "shell":
            # A validator/adapter exception can interpolate the command or its output.
            data["message"] = "Shell tool error (message hashed)."
            data.update(_audit_text(message, "message"))
        if details is not None:
            if "arguments" in details:
                details = {**details, "arguments": _audit_arguments(
                    details.get("tool"), details["arguments"])}
            data["details"] = details
        
        self.log_event(EventType.ERROR, data)
    
    def log_validation_fail(
        self,
        tool_name: str,
        arguments: Dict[str, Any],
        errors: list[str],
    ) -> None:
        """Log a validation failure event.
        
        Convenience method for logging VALIDATION_FAIL events.
        
        Args:
            tool_name: Name of the tool with invalid arguments.
            arguments: The invalid arguments.
            errors: List of validation error messages.
        
        Example:
            >>> logger.log_validation_fail(
            ...     "files",
            ...     {},
            ...     ["'query' is a required property"]
            ... )
        """
        data = {
            "tool": tool_name,
            "arguments": _audit_arguments(tool_name, arguments),
            "errors": ([_audit_text(error, "error") for error in errors]
                       if tool_name == "shell" else errors),
        }
        self.log_event(EventType.VALIDATION_FAIL, data)
    
    def _json_serializer(self, obj: Any) -> Any:
        """Custom JSON serializer for complex objects.
        
        Handles serialization of objects that json.dump doesn't
        support by default.
        
        Args:
            obj: Object to serialize.
        
        Returns:
            JSON-serializable representation.
        
        Raises:
            TypeError: If object cannot be serialized.
        """
        if isinstance(obj, datetime):
            return obj.isoformat()
        if isinstance(obj, Path):
            return str(obj)
        if isinstance(obj, bytes):
            return obj.decode("utf-8", errors="replace")
        if hasattr(obj, "__dict__"):
            return obj.__dict__
        if hasattr(obj, "to_dict"):
            return obj.to_dict()
        
        raise TypeError(f"Object of type {type(obj)} is not JSON serializable")
    
    @contextmanager
    def _locked(self, *, create: bool = False) -> Iterator[int]:
        """Serialize writers across processes without a replaceable lock file.

        macOS flock supports directory descriptors. Holding the same directory
        also pins all relative IO against parent/symlink substitution. Nested
        retention/rotation uses the already-held fd and the reentrant mutex.
        """
        with self._write_lock:
            if self._directory_fd is not None:
                yield self._directory_fd
                return
            directory: int | None = None
            try:
                directory = open_directory(self.log_path.parent, create=create)
                directory_info = os.fstat(directory)
                if directory_info.st_uid not in {0, os.geteuid()}:
                    raise AuditLogError("Audit directory has an unexpected owner.")
                if (directory_info.st_mode & (stat.S_IWGRP | stat.S_IWOTH)
                        and not directory_info.st_mode & stat.S_ISVTX):
                    raise AuditLogError("Audit directory permits unsafe replacement by other users.")
                deadline = self._clock.monotonic_ms() + self._LOCK_TIMEOUT_MS
                while True:
                    try:
                        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        if self._clock.monotonic_ms() >= deadline:
                            raise AuditLogError("Audit directory is busy.") from None
                        time.sleep(0.005)
            except (OSError, ValueError, AuditLogError) as exc:
                if directory is not None:
                    os.close(directory)
                if isinstance(exc, AuditLogError):
                    raise
                raise AuditLogError("Unable to open private audit directory.") from None
            self._directory_fd = directory
            try:
                yield directory
            finally:
                self._directory_fd = None
                os.close(directory)

    def _now(self) -> datetime:
        return datetime.fromtimestamp(self._clock.wall_ms() / 1000, tz=timezone.utc)

    @staticmethod
    def _file_fingerprint(info: os.stat_result) -> tuple[int, ...]:
        return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns,
                info.st_ctime_ns, info.st_mode, info.st_nlink, info.st_uid)

    def _open_file(
        self, directory: int, name: str, *, write: bool = False, create: bool = False,
    ) -> int:
        flags = os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK
        flags |= (os.O_WRONLY | os.O_APPEND) if write else os.O_RDONLY
        if create:
            flags |= os.O_CREAT | os.O_EXCL
        fd = os.open(name, flags, 0o600, dir_fd=directory)
        try:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
                    or info.st_uid != os.geteuid()):
                raise AuditLogError("Audit file must be an owned regular file without hard links.")
            if write and not info.st_mode & stat.S_IWUSR:
                raise AuditLogError("Audit archive is read-only.")
            return fd
        except BaseException:
            os.close(fd)
            raise

    def _scan_fd(self, fd: int, *, known_tail: str = "") -> AuditScan:
        before = self._file_fingerprint(os.fstat(fd))
        os.lseek(fd, 0, os.SEEK_SET)
        with os.fdopen(os.dup(fd), "rb") as stream:
            result = scan_records(
                stream, current_box=self._crypto_box or self._read_box,
                legacy_box=self._legacy_box, chain_key=self._chain_key, known_tail=known_tail,
            )
        if self._file_fingerprint(os.fstat(fd)) != before:
            raise AuditLogError("Audit file changed during verification.")
        return result

    def _archive_prefix(self, identity: tuple[int, int]) -> str:
        return f"{self.log_path.stem}.{identity[0]:x}-{identity[1]:x}."

    def _known_rotation(self, directory: int) -> bool:
        """An inode change is legitimate only if our known history is archived.

        The filename is an index, not authority: every candidate is checked with
        the HMAC key and must contain the previously observed tail. No persisted
        mutable head or unauthenticated rotation marker is trusted.
        """
        if self._identity is None or not self._last_entry_hash:
            return True
        prefix = self._archive_prefix(self._identity)
        with os.scandir(directory) as entries:
            for index, entry in enumerate(entries):
                if index >= 4096:
                    raise AuditLogError("Audit archive lookup exceeds its bound.")
                if not entry.name.startswith(prefix) or not entry.name.endswith(".jsonl"):
                    continue
                try:
                    fd = self._open_file(directory, entry.name)
                    try:
                        scanned = self._scan_fd(fd, known_tail=self._last_entry_hash)
                        if scanned.known_tail_seen and scanned.encoding in {"plain-v2", "sealed-v2"}:
                            return True
                    finally:
                        os.close(fd)
                except (OSError, AuditLogError):
                    continue
        return False

    def _refresh(self, directory: int, *, force: bool = False, startup: bool = False) -> AuditScan:
        """Verify external changes before appending, retaining known-tail checks."""
        fd: int | None = None
        try:
            try:
                fd = self._open_file(directory, self.log_path.name)
            except FileNotFoundError:
                if not self._known_rotation(directory):
                    raise AuditLogError("Audit log is missing without a verified archive.") from None
                self._forget_segment()
                return self._scan
            info = os.fstat(fd)
            fingerprint = self._file_fingerprint(info)
            identity = (info.st_dev, info.st_ino)
            if not force and not startup and fingerprint == self._fingerprint:
                return self._scan
            changed_identity = self._identity is not None and identity != self._identity
            if changed_identity and not self._known_rotation(directory):
                raise AuditLogError("Audit file was replaced without a verified archive.")
            known = "" if changed_identity else self._last_entry_hash
            scanned = self._scan_fd(fd, known_tail=known)
            if not scanned.known_tail_seen:
                raise AuditLogError("Audit tail does not match the last known event.")
            wanted = "sealed-v2" if self._crypto_box is not None else "plain-v2"
            self._read_only = self._archive_path or not bool(info.st_mode & stat.S_IWUSR)
            if scanned.encoding is not None and scanned.encoding != wanted:
                if not startup or self._read_only:
                    raise AuditLogError("Audit format changed; reopen the active writer explicitly.")
                self._migrate(directory, fd, scanned)
                self._forget_segment()
                return self._refresh(directory, force=True)
            self._fingerprint, self._identity = fingerprint, identity
            self._last_entry_hash, self._scan = scanned.tail, scanned
            return scanned
        except OSError:
            raise AuditLogError("Unable to read private audit log.") from None
        finally:
            if fd is not None:
                os.close(fd)

    def _forget_segment(self) -> None:
        self._fingerprint, self._identity = None, None
        self._last_entry_hash = ""
        self._scan = AuditScan()
        self._read_only = self._archive_path

    def _check_current(self, directory: int, fd: int, expected: tuple[int, ...]) -> None:
        info = os.stat(self.log_path.name, dir_fd=directory, follow_symlinks=False)
        if (self._file_fingerprint(info) != expected
                or self._file_fingerprint(os.fstat(fd)) != expected):
            raise AuditLogError("Audit file changed before commit.")

    def _source_unchanged(self, directory: int, fd: int, expected: tuple[int, ...]) -> bool:
        try:
            self._check_current(directory, fd, expected)
            return True
        except (OSError, AuditLogError):
            return False

    @staticmethod
    def _write_all(fd: int, raw: bytes) -> None:
        remaining = memoryview(raw)
        while remaining:
            size = os.write(fd, remaining)
            if size <= 0:
                raise OSError("Incomplete audit write")
            remaining = remaining[size:]

    def _append(self, directory: int, raw: bytes, event: dict[str, Any]) -> None:
        if self._read_only:
            raise AuditLogError("Audit archive is read-only.")
        created = self._fingerprint is None
        fd = self._open_file(directory, self.log_path.name, write=True, create=created)
        try:
            before = self._file_fingerprint(os.fstat(fd))
            self._check_current(directory, fd, self._fingerprint or before)
            os.fchmod(fd, 0o600)
            self._write_all(fd, raw)
            os.fsync(fd)
            if created:
                os.fsync(directory)
            info = os.fstat(fd)
            self._check_current(directory, fd, self._file_fingerprint(info))
            self._identity = (info.st_dev, info.st_ino)
            self._fingerprint = self._file_fingerprint(info)
            self._last_entry_hash = event["integrity"]["entry_hash"]
            self._scan = replace(
                self._scan, count=self._scan.count + 1, tail=self._last_entry_hash,
                encoding="sealed-v2" if self._crypto_box is not None else "plain-v2",
                source_bytes=info.st_size, source_digest="", known_tail_seen=True,
            )
        except BaseException:
            # Never truncate a partially persisted record or pretend it was
            # acknowledged. The next operation must re-verify the actual bytes.
            self._fingerprint = None
            raise
        finally:
            os.close(fd)

    def _copy_archive(self, directory: int, source: int, *, read_only: bool) -> str:
        source_scan = self._scan_fd(source)
        info = os.fstat(source)
        identity = (info.st_dev, info.st_ino)
        timestamp = self._now().strftime("%Y%m%d_%H%M%S")
        name = f"{self._archive_prefix(identity)}{timestamp}-{uuid.uuid4().hex}.jsonl"
        fd = self._open_file(directory, name, write=True, create=True)
        try:
            os.lseek(source, 0, os.SEEK_SET)
            with os.fdopen(os.dup(source), "rb") as stream, os.fdopen(os.dup(fd), "wb") as archive:
                shutil.copyfileobj(stream, archive)
                archive.flush()
            # A completed copy call is not proof of a complete archive. Verify
            # both its chain and the digest of every copied byte before commit.
            check_fd = self._open_file(directory, name)
            try:
                if self._scan_fd(check_fd) != source_scan:
                    raise AuditLogError("Audit archive does not match its source.")
            finally:
                os.close(check_fd)
            if read_only:
                os.fchmod(fd, 0o400)
            os.fsync(fd)
            os.fsync(directory)
            return name
        except BaseException:
            # Even a failed flush can leave this as the only remaining copy.
            # Discard it only while the original name still holds the same
            # verified bytes; otherwise preserve whatever evidence remains.
            if self._source_unchanged(directory, source, self._file_fingerprint(info)):
                try:
                    os.unlink(name, dir_fd=directory)
                except OSError:
                    logger.error("Unable to remove an incomplete audit archive")
            raise
        finally:
            os.close(fd)

    def _migrate(self, directory: int, source: int, scanned: AuditScan) -> None:
        """Commit a prepared new anchor only after the unchanged archive is durable."""
        expected = self._file_fingerprint(os.fstat(source))
        archive: str | None = None
        pending: str | None = None
        committed = False
        try:
            anchor = signed_event({
                "timestamp": self._now().isoformat(),
                "event": "audit_migrated",
                "data": {
                    "source_digest": scanned.source_digest,
                    "source_final_hash": "sha256:" + scanned.tail[:32],
                    "source_bytes": scanned.source_bytes, "records": scanned.count,
                    "source_format": scanned.encoding,
                },
            }, "", self._chain_key)
            raw = encode_record(anchor, self._crypto_box)
            archive = self._copy_archive(directory, source, read_only=True)
            self._check_current(directory, source, expected)
            # Use the already always-blocked audit stem family, including when
            # the configured log lives directly in a shared parent (WP0.1).
            pending = f"{self.log_path.stem}.{uuid.uuid4().hex}.pending"
            fd = self._open_file(directory, pending, write=True, create=True)
            try:
                self._write_all(fd, raw)
                os.fsync(fd)
            finally:
                os.close(fd)
            self._check_current(directory, source, expected)
            os.replace(pending, self.log_path.name, src_dir_fd=directory, dst_dir_fd=directory)
            committed = True
            os.fsync(directory)
        except Exception:
            if not committed:
                # A concurrent removal/replacement may have made our verified
                # archive the only remaining copy even before our own commit.
                removable_archive = archive if self._source_unchanged(
                    directory, source, expected,
                ) else None
                for name in (pending, removable_archive):
                    if name is not None:
                        try:
                            os.unlink(name, dir_fd=directory)
                        except OSError:
                            logger.error("Unable to remove an incomplete audit migration file")
            # After replace, the archive is the only copy of old history. Never
            # remove it even if the final directory flush or diagnostics fail.
            raise AuditLogError("Audit migration did not complete; history was preserved.") from None

    def _decode_event(self, line: str) -> Dict[str, Any]:
        event, _ = decode_record(line, current_box=self._crypto_box or self._read_box,
                                 legacy_box=self._legacy_box)
        return event

    def read_events(
        self, event_type: Optional[EventType | str] = None, limit: Optional[int] = None,
    ) -> list[Dict[str, Any]]:
        """Best-effort display reader; use verification for integrity decisions."""
        events: list[Dict[str, Any]] = []
        try:
            with self._locked() as directory:
                fd = self._open_file(directory, self.log_path.name)
                with os.fdopen(fd, "rb") as stream:
                    for index, raw in raw_records(stream):
                        if not raw.strip():
                            continue
                        try:
                            event = self._decode_event(raw.decode("utf-8"))
                            if event_type and event.get("event") != str(event_type):
                                continue
                            events.append(event)
                            if limit and len(events) >= limit:
                                break
                        except Exception:
                            logger.warning("Skipping unreadable audit record at line %d", index)
        except FileNotFoundError:
            pass
        except (OSError, AuditLogError):
            logger.error("Unable to read audit log")
        return events

    def verify_integrity_chain(self) -> tuple[bool, str]:
        """Check every record, including known-tail continuity after another writer."""
        try:
            with self._locked() as directory:
                self._refresh(directory, force=True)
            return True, "ok"
        except AuditLogError as exc:
            return False, str(exc)
        except (OSError, UnicodeError):
            return False, "Unable to read audit log."

    def prune_older_than(self, *, days: int) -> int:
        """Archive a wholly expired segment; mixed or damaged history stays intact."""
        if days <= 0:
            return 0
        try:
            with self._locked() as directory:
                scanned = self._refresh(directory, force=True)
                if not scanned.count or self._read_only:
                    return 0
                threshold = self._now() - timedelta(days=days)
                fd = self._open_file(directory, self.log_path.name)
                with os.fdopen(fd, "rb") as stream:
                    for _, raw in raw_records(stream):
                        if not raw.strip():
                            continue
                        event = self._decode_event(raw.decode("utf-8"))
                        timestamp = event.get("timestamp")
                        if not isinstance(timestamp, str):
                            return 0
                        value = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
                        if value.tzinfo is None:
                            value = value.replace(tzinfo=timezone.utc)
                        if value >= threshold:
                            return 0
                if self.rotate_log(max_size_bytes=1) is not None:
                    return scanned.count
        except Exception:
            logger.warning("Preserving unreadable audit segment during retention")
        return 0

    def get_log_size(self) -> int:
        with self._locked() as directory:
            try:
                fd = self._open_file(directory, self.log_path.name)
            except FileNotFoundError:
                return 0
            try:
                return os.fstat(fd).st_size
            finally:
                os.close(fd)

    def rotate_log(self, max_size_bytes: int = 10 * 1024 * 1024) -> Optional[Path]:
        """Archive whole bytes durably, then remove the active name (never rewrite)."""
        with self._locked() as directory:
            archive: str | None = None
            source: int | None = None
            expected: tuple[int, ...] | None = None
            committed = False
            try:
                scanned = self._refresh(directory)
                if (not scanned.count or scanned.source_bytes < max_size_bytes or self._read_only):
                    return None
                source = self._open_file(directory, self.log_path.name)
                expected = self._file_fingerprint(os.fstat(source))
                if expected != self._fingerprint:
                    raise AuditLogError("Audit file changed before rotation.")
                archive = self._copy_archive(directory, source, read_only=False)
                self._check_current(directory, source, expected)
                os.unlink(self.log_path.name, dir_fd=directory)
                committed = True
                self._forget_segment()
                os.fsync(directory)
            except (OSError, AuditLogError):
                if committed:
                    raise AuditLogError("Audit rotation committed; directory flush failed.") from None
                if (archive is not None and source is not None and expected is not None
                        and self._source_unchanged(directory, source, expected)):
                    try:
                        os.unlink(archive, dir_fd=directory)
                    except OSError:
                        logger.error("Unable to remove an incomplete audit archive")
                logger.error("Audit rotation refused; available history preserved")
                return None
            finally:
                if source is not None:
                    os.close(source)
            rotated_path = self.log_path.parent / archive
            # Outside rollback: a broken diagnostic handler cannot erase history.
            logger.info("Rotated audit log to: %s", rotated_path)
            return rotated_path

    def _resolve_retention_days(self) -> int:
        raw_env = os.environ.get("AI_AGENT_AUDIT_RETENTION_DAYS")
        if raw_env:
            try:
                return int(raw_env)
            except ValueError:
                logger.warning("Invalid AI_AGENT_AUDIT_RETENTION_DAYS=%r; falling back.", raw_env)
        # Best effort: align with browse compliance retention policy when present.
        policy_path = (
            Path(__file__).resolve().parent
            / "tools"
            / "data"
            / "browse_compliance_policy.json"
        )
        try:
            with open(policy_path, "r", encoding="utf-8") as f:
                payload = json.load(f)
            retention = payload.get("retention", {})
            return int(retention.get("audit_retention_days", 30))
        except Exception:
            return 30
