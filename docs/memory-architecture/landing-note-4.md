# Session 7 landing note 4: prompt size per model call (the owner's tool-call speed)

Branch `feat/prompt-size`. Verified offline only: no live or paid call, no app launch. No model or
thinking-level change (the owner's call).

The owner: "improve agent tool calling speed significantly; it takes ages calling tools, even in
parallel". His log had a model-call median of 3.67 s, and a trivial prompt sent 40.1K input tokens.
Model turns dominate, and each one re-sent a large fixed prefix.

## Measured (`tests/benchmarks/prompt_budget.py`: the real backend, a recording mock; tokens = characters / 4)

| Turn | Before | After | Cached share of later calls |
|---|---|---|---|
| Trivial chat ("Remember: I'm vegetarian…") | 18.9K (system 11.4K, tools 7.4K for 16 tools) | **9.5K** (6.1K, 3.4K for 6) | 96–97% |
| CSV tool chain (find, read, answer) | 19.1–20.6K per step | **11.2–12.7K** | 90–98% |
| 12-exchange chat, follow-up | ~27K | **14.1K** (contents 7.9K → 4.7K) | ~66% |

## What changed

| Item | What | Tests |
|---|---|---|
| Tool belt | **No longer restates each tool's description and arguments**, which come with its declaration. It names the tools and keeps the routing guidance. | `test_system_prompt` |
| Per-request tools | **A core set** (files, shell, browse_web, request_permission, search_past_chats, grant_folder_access) **plus groups that join** on the request's words, on a tool the owner names, or because this chat already used them. The groups are agents, screen, notes and tables, plus skills and the blackboard where they apply. The set is chosen once per request in a fixed order, so a tool chain repeats its prefix. A captured table adds `artifact` at the next step, because the capture's note tells the model to use it. Selection only narrows, after the mode's own filter; every call still meets the tool's checks and cards. | `test_tool_selection` (7) |
| Sections with their tool | The notes guidance (~1.8K) is sent only with `manage_notes`. The search practices appear once (the belt's copy). | `test_system_prompt` |
| Cache-friendly order | **The system instruction starts with the byte-stable base.** Identity, settings, device, skills, project instructions and the mode's addition follow it, least volatile first. Before, each was prepended, so a change in mode, project or device moved every byte after it. | budget test |
| Recall dedupe | **A recalled memory already among the recent turns isn't sent twice.** Every exchange is saved as a history memory, so recall returned the chat's own recent exchanges beside them. Such hits are omitted as `duplicate_of_recent_turns`. | `test_prompt_budget` |
| Budget pin | A trivial turn stays ≤ 10K tokens with ≤ 7 tools, and a tool chain keeps one tool set with ≥ 85% repeated prefix. | `test_prompt_budget` |
| Usage journal | Per-call detail is kept 3 months (~2 KB a call, from Session 2's soak). Session 6's ledger keeps the totals. | `test_store_retention` |

## Delivery and context follow-up

Ordinary chat uses one generation when the model answers directly. A request for fresh external
facts, a lookup, or a recommendation can trigger a draft audit if the model has not browsed.
“Suggest” counts as a recommendation. An explicit tools-off or conversation-only request suppresses
the audit. The recording-provider test counts calls through the ordinary chat entry point.

Tool declarations retain their validation and describe their actions once. Owner steering and
captured table results refresh the tool roster for the next step. New mode-eligible tools stay
available until given an explicit routing rule. Helper mail is available in team tasks and runs.

A conversation memory is omitted as a duplicate only when both its question and its answer appear
together in the visible, selected recent turns. Evidence outside an excerpt or the token budget
remains eligible for retrieval.
