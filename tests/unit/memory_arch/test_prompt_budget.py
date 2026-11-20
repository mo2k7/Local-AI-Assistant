"""The per-turn prompt budget, pinned on the real backend (owner, 2026-10-27: "it takes ages
calling tools"; a trivial turn used 40.1K input tokens). The real run_server, orchestrator, tools
and context assembly; google-genai is the recording stand-in (offline, no spend). Sizes are
characters / 4, as the harness reports them (tests/benchmarks/prompt_budget.py)."""

from __future__ import annotations

import asyncio

from tests.benchmarks import prompt_budget as harness

TRIVIAL_BUDGET = 10_000        # tokens for a trivial chat turn, everything included
TRIVIAL_TOOLS = 7


def test_a_trivial_turn_fits_the_budget_and_a_tool_chain_repeats_its_prefix():
    turns, scripts, files = harness.scenario()
    rows = dict(asyncio.run(harness.measure(turns, scripts=scripts, files=files)))
    trivial = rows[harness.TRIVIAL]
    assert len(trivial) == 1        # An ordinary request gets one semantic model call.
    assert len(rows[harness.FOLLOW_UP]) == 2  # A suggestion gets the draft audit.
    first = trivial[0]
    print(harness.report(list(rows.items())))
    assert first.total <= TRIVIAL_BUDGET, f"a trivial turn sends {first.total} tokens"
    assert first.tool_count <= TRIVIAL_TOOLS
    chain = rows[harness.CSV_TASK]
    assert len(chain) >= 3                                        # find, read, then the answer
    assert len({s.tool_count for s in chain}) == 1                # one tool set for the chain
    later = chain[1:]
    assert all(s.shared >= 0.85 * s.total for s in later), \
        "a tool chain's later steps must repeat their prefix (cache-friendly)"


def test_a_recalled_memory_already_in_the_recent_turns_isnt_sent_twice():
    """In a long chat, recall returned the chat's own recent exchanges (each is saved as a
    history memory) beside the same exchanges in the recent context: ~3K tokens twice."""
    from types import SimpleNamespace

    from agent_host.memory.context_compose import PromptComposer

    recent = [("user", "Plan three vegetarian days in Faro for May"),
              ("assistant", "Here is a three-day plan with markets and museums.")]

    def hit(memory_id: str, content: str):
        return SimpleNamespace(memory_id=memory_id, session_id="chat-1", score=0.9,
                               content=content, policy_flags=(), trust_flags=())

    duplicate = hit("m-dup", "User request: Plan three vegetarian days in Faro for May\n"
                             "Assistant reported (not independently verified): Here is a three-day plan with markets and museums.")
    different = hit("m-other", "User request: Plan three vegetarian days in Faro for May\n"
                    "Assistant reported (not independently verified): The museum was closed.")
    older = hit("m-old", "User request: Plan three vegetarian days in Lisbon for May\n"
                         "Assistant reported (not independently verified): Alfama first.")
    fact = hit("m-fact", "I prefer trains to buses when travelling.")
    text, manifest = PromptComposer().compose(prompt="Which had the best museums?",
                                              recent_turns=recent,
                                              semantic_hits=[duplicate, older, fact, different])
    assert "Lisbon" in text and "trains to buses" in text
    assert "The museum was closed." in text
    assert "memory=m-dup" not in text
    omitted = {o.item_id: o.why for o in manifest.omitted}
    assert omitted.get("hit:m-dup") == "duplicate_of_recent_turns"

def test_a_small_recall_survives_when_the_recent_turn_is_over_budget():
    from types import SimpleNamespace

    from agent_host.memory.context_compose import PromptComposer

    fact = "The lift closes at five."
    hit = SimpleNamespace(memory_id="m-fact", session_id="chat-1", score=1,
                          content=fact, policy_flags=(), trust_flags=())
    text, manifest = PromptComposer().compose(
        prompt="When does it close?", recent_turns=[("assistant", fact + " More text." * 500)],
        semantic_hits=[hit], input_limit_tokens=350)
    assert "memory=m-fact" in text and fact in text
    assert any(o.item_id == "recent:0" and o.why == "over_budget" for o in manifest.omitted)


def test_recall_preserves_evidence_outside_the_visible_excerpt():
    from types import SimpleNamespace

    from agent_host.memory.context_compose import PromptComposer

    fact = "The lift closes at five."
    hit = SimpleNamespace(memory_id="m-fact", session_id="chat-1", score=1, content=fact,
                          policy_flags=(), trust_flags=())
    recent = [("assistant", "Start." * 700 + fact), ("user", "And on Sunday?"),
              ("assistant", "Ask the operator.")]
    text, _ = PromptComposer().compose(prompt="When does it close?", recent_turns=recent,
                                      semantic_hits=[hit])
    assert "memory=m-fact" in text and fact in text
