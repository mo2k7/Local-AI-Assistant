"""Spec §21.4: what the owner reads says what happens in plain words, never the implementation
(layers, stores, ids, tokens, triggers). Covers every owner-facing string Session 7's backend
sends: Compact Now replies and refusals, skip notes, run status lines, the oversize refusal and
the optimization switches' labels and reasons."""

from __future__ import annotations

import asyncio
import json
import re
from types import SimpleNamespace

import pytest

from agent_host.composition import MemoryArchServices
from agent_host.core.context.assembler import ContextTooLarge, context_too_large_message
from agent_host.core.knowledge.flags import FLAGS
from agent_host.core.use_cases.manage_memory_arch import MemoryArchUseCases

JARGON = re.compile(r"\b(L[1-4]|arch\.db|sidecar|manifest|RECOVERY|ECONOMIC|CAPACITY|evidence|"
                    r"token(s)?|payload|record_id|request_id|run_id|scope|ledger|journal|"
                    r"function_response|stub|rehydrat\w*|cache_prefix|ADR)\b", re.IGNORECASE)


def _owner_strings() -> list[str]:
    out = list(MemoryArchServices.SKIP_NOTES.values())
    for spec in FLAGS:
        out += [spec.label, spec.why]
    out.append("Stored 3 finished results to keep this task light; the agent can read them back.")
    uc = MemoryArchUseCases(manifests=None, compact_running=lambda _t: True,
                            fresh_window=lambda _s: True)

    class _Client:
        is_local_owner = True
        sent: list[dict] = []

        async def send(self, data: bytes) -> None:
            self.sent.append(json.loads(data))

    for params in ({"request_id": "r1"}, {"session_id": "s1"}):
        client = _Client()
        asyncio.run(uc.handlers()["context.compact"](SimpleNamespace(id="x", params=params),
                                                     client))
        out.append(json.loads(client.sent[-1]["result"]["content"])["note"])
    out.append(context_too_large_message(ContextTooLarge(250_000, 200_000, ("request",)),
                                         "gemini-3.6-flash"))
    return out


@pytest.mark.parametrize("text", _owner_strings())
def test_owner_facing_words_never_name_the_implementation(text):
    found = JARGON.search(text)
    # The oversize refusal states the sizes in tokens on purpose: that's the unit the model's
    # limit is stated in, and the owner needs the number to act on it.
    if found and found.group(0).lower() == "tokens" and "can read at once" in text:
        return
    assert found is None, f"{found.group(0)!r} in: {text}"
