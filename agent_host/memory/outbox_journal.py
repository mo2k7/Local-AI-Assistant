"""Bounded metadata-only outbox snapshots, including legacy journal scrubbing.

This is acknowledgement bookkeeping, not the append-only audit log. Atomic
replacement removes legacy plaintext and bounds storage without payload replay.
All filesystem operations hold no-follow directory/file descriptors.
"""

from __future__ import annotations

import json
import os
import pwd
import stat
import uuid
from collections.abc import Sequence
from contextlib import ExitStack
from dataclasses import asdict
from pathlib import Path
from typing import Any

from agent_host.contracts.ports.outbox_journal import OutboxEntry
from agent_host.contracts.types.errors import AdapterError
from agent_host.memory.private_files import is_shared_directory, open_directory, storage_path


class MetadataOutboxJournal:
    def __init__(
        self, path: Path, *, max_bytes: int = 16 * 1024 * 1024, max_records: int = 2000,
        shared_roots: Sequence[Path] = (),
    ) -> None:
        for limit in (max_bytes, max_records):
            if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
                raise ValueError("Outbox limits must be positive integers")
        self._path = storage_path(path)
        self._max_bytes, self._max_records = max_bytes, max_records
        self._homes = (Path.home(), Path(pwd.getpwuid(os.getuid()).pw_dir))
        self._shared_roots = tuple(shared_roots)
        self._check_parent()

    def _check_parent(self) -> None:
        if is_shared_directory(self._path.parent, self._homes, self._shared_roots):
            raise ValueError("The outbox requires a dedicated store directory")

    def _directory(self, resources: ExitStack, *, create: bool) -> int:
        self._check_parent()
        directory = open_directory(self._path.parent, create=create)
        resources.callback(os.close, directory)
        info = os.fstat(directory)
        if info.st_uid != os.getuid():
            raise ValueError("Outbox directory must be owned by this user")
        return directory

    def _open_existing(self, directory: int, resources: ExitStack) -> int:
        descriptor = os.open(
            self._path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
            dir_fd=directory,
        )
        resources.callback(os.close, descriptor)
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise ValueError("Unsafe outbox file")
        if info.st_size > self._max_bytes:
            raise ValueError("Outbox file exceeds its size limit")
        return descriptor

    @staticmethod
    def _entry(record: Any) -> OutboxEntry | None:
        if not isinstance(record, dict):
            return None
        if "payload" in record:
            # Legacy journals held every message and raw content. Only recover
            # required ACK metadata; never return or rewrite any payload value.
            if record.get("ack_required") is not True or not isinstance(record["payload"], dict):
                return None
            message_type = record["payload"].get("type")
        else:
            message_type = record.get("message_type")
        if not isinstance(message_type, str):
            return None
        try:
            return OutboxEntry(
                message_id=record["message_id"], request_id=record["request_id"],
                message_type=message_type, sequence=record["sequence"],
                created_at=record["created_at"], attempts=record.get("attempts", 0),
            )
        except (KeyError, TypeError, ValueError, OverflowError):
            return None

    def load(self) -> tuple[OutboxEntry, ...]:
        try:
            with ExitStack() as resources:
                try:
                    directory = self._directory(resources, create=False)
                    descriptor = self._open_existing(directory, resources)
                except FileNotFoundError:
                    return ()
                with os.fdopen(descriptor, "rb", closefd=False) as handle:
                    data = handle.read(self._max_bytes + 1)
                if len(data) > self._max_bytes:
                    raise ValueError("Outbox file exceeds its size limit")
            entries: dict[str, OutboxEntry] = {}
            for line in data.splitlines():
                try:
                    event = json.loads(line)
                except (ValueError, RecursionError):
                    continue
                if not isinstance(event, dict):
                    continue
                message_id = event.get("message_id")
                if not isinstance(message_id, str):
                    continue
                if event.get("event") == "acked":
                    entries.pop(message_id, None)
                elif event.get("event") == "queued":
                    entry = self._entry(event.get("record"))
                    if entry is not None and entry.message_id == message_id:
                        entries[message_id] = entry
                        if len(entries) > self._max_records:
                            raise ValueError("Outbox acknowledgement capacity exceeded")
            recovered = tuple(entries.values())
            self.save(recovered)  # Scrub legacy content before the service can start.
            return recovered
        except AdapterError:
            raise
        except Exception as exc:
            raise AdapterError("Could not load outbox metadata", source="outbox", cause=exc) from exc

    def save(self, entries: tuple[OutboxEntry, ...]) -> None:
        try:
            if len(entries) > self._max_records:
                raise ValueError("Outbox acknowledgement capacity exceeded")
            # Rebuild the exact allowed type. asdict(entry) on a future subclass
            # would silently persist its extra fields, possibly including content.
            metadata = tuple(OutboxEntry(
                message_id=entry.message_id, request_id=entry.request_id,
                message_type=entry.message_type, sequence=entry.sequence,
                created_at=entry.created_at, attempts=entry.attempts,
            ) for entry in entries)
            data = b"".join(
                (json.dumps({"event": "queued", "message_id": entry.message_id,
                             "record": asdict(entry)}, allow_nan=False, sort_keys=True) + "\n")
                .encode("utf-8") for entry in metadata
            )
            if len(data) > self._max_bytes:
                raise ValueError("Outbox file exceeds its size limit")
            with ExitStack() as resources:
                directory = self._directory(resources, create=True)
                try:
                    self._open_existing(directory, resources)
                except FileNotFoundError:
                    pass
                os.fchmod(directory, 0o700)
                temporary = ".pending-" + uuid.uuid4().hex
                descriptor = os.open(
                    temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                    0o600, dir_fd=directory,
                )

                def remove_pending() -> None:
                    if temporary:
                        try:
                            os.unlink(temporary, dir_fd=directory)
                        except OSError:
                            pass

                # Never clean up a name whose exclusive creation did not succeed.
                resources.callback(remove_pending)
                with ExitStack() as file_resources:
                    file_resources.callback(os.close, descriptor)
                    with os.fdopen(descriptor, "wb", closefd=False) as handle:
                        os.fchmod(descriptor, 0o600)
                        handle.write(data)
                        handle.flush()
                        os.fsync(descriptor)
                os.replace(temporary, self._path.name, src_dir_fd=directory, dst_dir_fd=directory)
                temporary = ""
                os.fsync(directory)
        except Exception as exc:
            raise AdapterError("Could not save outbox metadata", source="outbox", cause=exc) from exc
