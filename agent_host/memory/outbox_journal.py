"""Removes the retired IPC acknowledgement journal (``reliability/ipc_outbox.jsonl``).

The outbox no longer tracks acknowledgements (owner decision, 2026-10-27), so the first start
of this version deletes the old file. Only that exact name goes: a backup beside it (for
example ``ipc_outbox.jsonl.full-<time>.bak``) stays for the owner. The directory is held
without following links and the name is unlinked relative to it, so a link at that name is
removed itself and whatever it points at is never touched.
"""

from __future__ import annotations

import os
from pathlib import Path

from agent_host.memory.private_files import open_directory, storage_path

RETIRED_JOURNAL = "ipc_outbox.jsonl"


def remove_retired_outbox_journal(reliability_root: Path) -> bool:
    """Delete ``<reliability_root>/ipc_outbox.jsonl``; True if a file was removed.

    Raises OSError when the name exists but can't be removed (a folder, no permission).
    """
    try:
        directory = open_directory(storage_path(reliability_root))
    except FileNotFoundError:
        return False
    try:
        os.unlink(RETIRED_JOURNAL, dir_fd=directory)
    except FileNotFoundError:
        return False
    finally:
        os.close(directory)
    return True
