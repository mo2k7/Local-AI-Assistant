"""CLI tool to decrypt an encrypted audit log.

Usage::

    python -m agent_host.tools.decrypt_audit /path/to/audit.log
    python -m agent_host.tools.decrypt_audit /path/to/audit.log --output /tmp/decrypted.jsonl
"""

import argparse
import fcntl
import json
import os
import stat
import sys
from contextlib import ExitStack
from pathlib import Path

from agent_host.memory.audit_codec import decode_record, raw_records, scan_records
from agent_host.memory.crypto import CryptoBox
from agent_host.memory.keychain import get_existing_master_key
from agent_host.memory.private_files import open_directory, storage_path
from agent_host.memory.purpose_keys import derive_purpose_key


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description="Verify and export a current or legacy audit segment without modifying it"
    )
    parser.add_argument("input", type=Path, help="Path to the encrypted audit log")
    parser.add_argument(
        "--output", "-o", type=Path, default=None,
        help="New private output file; an existing path is never overwritten (defaults to stdout)",
    )
    args = parser.parse_args(argv)

    created: tuple[int, str, int, int] | None = None
    success = False
    try:
        with ExitStack() as stack:
            source = storage_path(args.input)
            directory = open_directory(source.parent)
            stack.callback(os.close, directory)
            # A live writer holds EX on this same directory. Fail promptly if
            # busy; never export a mixture of records from two generations.
            fcntl.flock(directory, fcntl.LOCK_SH | fcntl.LOCK_NB)
            fd = os.open(source.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK,
                         dir_fd=directory)
            stream = stack.enter_context(os.fdopen(fd, "rb"))
            before = os.fstat(fd)
            if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
                    or before.st_uid != os.geteuid()):
                raise ValueError("Invalid source")
            master = get_existing_master_key()
            current_box = CryptoBox(derive_purpose_key(master.raw, "audit-log"))
            legacy_box = CryptoBox(master.raw)
            scan_records(stream, current_box=current_box, legacy_box=legacy_box,
                         chain_key=derive_purpose_key(master.raw, "audit-chain"))
            stream.seek(0)
            out_handle = sys.stdout
            output_directory: int | None = None
            if args.output is not None:
                output = storage_path(args.output)
                output_directory = open_directory(output.parent)
                stack.callback(os.close, output_directory)
                output_fd = os.open(
                    output.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                    0o600, dir_fd=output_directory,
                )
                output_info = os.fstat(output_fd)
                created = (output_directory, output.name, output_info.st_dev, output_info.st_ino)
                out_handle = stack.enter_context(os.fdopen(output_fd, "w", encoding="utf-8"))
            try:
                for _, raw in raw_records(stream):
                    if not raw.strip():
                        continue
                    event, _ = decode_record(raw.decode("utf-8"), current_box=current_box,
                                             legacy_box=legacy_box)
                    # ASCII escapes also preserve valid JSON surrogate escapes
                    # that cannot be emitted as standalone UTF-8 code points.
                    out_handle.write(json.dumps(event, ensure_ascii=True, allow_nan=False) + "\n")
                after = os.fstat(fd)
                if ((before.st_size, before.st_mtime_ns, before.st_ctime_ns)
                        != (after.st_size, after.st_mtime_ns, after.st_ctime_ns)):
                    raise ValueError("Input changed")
                out_handle.flush()
                if output_directory is not None:
                    os.fsync(out_handle.fileno())
                    os.fsync(output_directory)
                success = True
            finally:
                if created is not None and not success:
                    parent, name, device, inode = created
                    try:
                        info = os.stat(name, dir_fd=parent, follow_symlinks=False)
                        if (info.st_dev, info.st_ino) == (device, inode):
                            os.unlink(name, dir_fd=parent)
                    except OSError:
                        pass
    except Exception:
        # Parse/crypto/OS exceptions may include plaintext or private filenames.
        print("Error: audit export could not complete; input was not modified.", file=sys.stderr)
        raise SystemExit(1) from None


if __name__ == "__main__":
    main()
