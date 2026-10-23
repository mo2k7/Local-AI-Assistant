"""Bounded Spotlight subprocesses, with no shell or query-language interpolation."""

import asyncio
from collections.abc import Sequence
from pathlib import Path

from agent_host.contracts.types.errors import AdapterError


class SpotlightAdapter:
    async def query(self, text: str, roots: Sequence[Path], limit: int) -> list[Path]:
        # Escape the literal before placing it in a Spotlight string expression.
        literal = text.replace("\\", "\\\\").replace('"', '\\"')
        expression = f'kMDItemFSName == "*{literal}*"cd || kMDItemTextContent == "{literal}"cd'

        async def query_root(root: Path) -> list[Path]:
            process = None
            try:
                async with asyncio.timeout(3):
                    process = await asyncio.create_subprocess_exec(
                        "/usr/bin/mdfind", "-0", "-onlyin", str(root), expression,
                        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
                        limit=65536,
                    )
                    assert process.stdout is not None
                    paths: list[Path] = []
                    while len(paths) < limit:
                        try:
                            raw = await process.stdout.readuntil(b"\0")
                        except asyncio.IncompleteReadError:
                            break
                        paths.append(Path(raw[:-1].decode("utf-8", errors="surrogateescape")))
                    if len(paths) < limit and await process.wait() != 0:
                        raise AdapterError("Spotlight exited unsuccessfully", source="spotlight")
                    return paths
            except (OSError, TimeoutError, ValueError, asyncio.LimitOverrunError) as exc:
                raise AdapterError("Spotlight unavailable", source="spotlight", cause=exc) from exc
            finally:
                if process is not None and process.returncode is None:
                    try:
                        process.kill()
                    except ProcessLookupError:
                        pass
                    await process.wait()

        batches = await asyncio.gather(*(query_root(root) for root in roots))
        return [path for batch in batches for path in batch][:limit]
