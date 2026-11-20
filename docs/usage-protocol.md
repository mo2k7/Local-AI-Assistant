# Usage protocol (backend ↔ Mac app)

The usage meter (Session 6): input, output and cached tokens and their cost, live under a
reply while it streams, per chat in its header, and by day, model and chat on the Usage page.
Transport is the existing JSON-RPC 2.0 over WebSocket. Code: ledger
`agent_host/core/services/usage_ledger.py`, store `agent_host/adapters/storage/usage_store.py`
(`<state>/usage/usage.json`), handlers `agent_host/core/use_cases/manage_usage.py`.

**One source of truth.** Every model call reports a `ModelCallUsage`
(`contracts/types/usage.py`); the ledger is one more usage observer beside Session 3's daily
spend ledger, and prices with the same table (`core/mission/pricing.py`). Cached input tokens
(`cached_content_token_count`) are part of the input and bill at the model's cached rate; a
model without one, and any unknown model, bills them at the full input rate (`estimated`).

**Counts only.** The ledger keeps tokens, calls and dollars per local day (newest 62), per
model, per chat (a conversation session; an agent run's thread is one too) and per chat for
its lifetime (newest 5,000). Never prompt or answer text, titles or request ids. Calls outside
any prompt (computer use's planner, background helpers) count under chat `""`.

Feature: `usage.live` in `auth.hello.features`. Both methods are UI-only
([redesign-protocol.md](redesign-protocol.md) §6).

## 1. Totals

Every total is this object:

| Field | Type | Meaning |
|---|---|---|
| `calls` | int | Model calls counted. |
| `tokens_in` | int | Every input token, cached ones included. |
| `tokens_out` | int | Answer tokens. |
| `tokens_thinking` | int | Thinking tokens (billed at the output rate). |
| `tokens_cached` | int | The part of `tokens_in` served from the provider's cache. |
| `cost_usd` | number | US dollars, 6 decimals. |
| `estimated` | bool | An unknown model, an unreported count or an impossible cached count. |

## 2. Requests (app → backend)

Replies are `result` messages whose `result.content` is a JSON string.

### 2.1 `usage.summary`

| Param | Type | Meaning |
|---|---|---|
| `period` | string | `today` (default) or `month` (this calendar month, local time). |

Reply: `{"period", "from", "to", "total", "speculative", "by_model": [{"model", ...totals}],
"by_chat": [{"session_id", ...totals}], "prices_as_of", "cached_prices_as_of"}`. `speculative` is
the part of `total` spent preparing drafts while the owner typed (`prompt.prepare`: embeddings,
counts estimated from the text, so `estimated` is true). Rows are
ordered by cost, most first, at most 200 each. Bad params: `invalid_params`.

### 2.2 `usage.chat`

| Param | Type | Meaning |
|---|---|---|
| `session_id` | string | The chat (1–128 characters). |

Reply: `{"session_id", "total"}`: the chat's lifetime total, including a call still streaming.

When the chat delegated work (Session 3's `delegate`), the reply also carries `"helpers"` (a
totals object: every helper agent's thread summed, a helper's streaming call included) and
`"helper_count"` (helpers with any usage). `total` stays the chat's own; the app shows both
together. A helper is a run whose `lead_session` is this chat, or whose `parent` run's thread is
this session. The fields are absent when there are none, so an older app shows what it did.

## 3. Broadcast (backend → app)

`system` lifecycle event, domain `usage`, action `changed`, at most four a second per chat
and only when something changed:

```json
{"session_id": "…", "request_id": "…", "request": {totals}, "chat": {totals}, "today": {totals}}
```

`request` is the prompt's own usage so far (the meter under a streaming reply), `chat` the
chat's lifetime total (its header), `today` everyone's total today. A chat with helpers also gets
`helpers` and `helper_count` (as in `usage.chat`). A helper's call also sends its lead chat an
event with `request_id: ""`, which moves the lead's header but never the meter under its reply. While a model call
streams, its running counts (from the provider's per-chunk metadata) are included; they are
display only and are replaced by the call's final count. The spend cap and the ledger's
stored totals count final counts only.
