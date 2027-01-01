# Phase 13 — Recorder/live contract correction : Research

date: 2027-01-01
source: read-only audit of PR #30 head `8e0905e` and upstream kazuho/citri v0.2.6 references
audience: PM and implementation planner

## 1. Existing snapshot boundary

`Recorder#record` handles `:start`, `:progress`, and `:finish`. `Recorder#snapshot` is the shared payload producer for `/metrics` and the SSE path. Current top-level keys remain:

- `engine`
- `live`
- `requests`
- `requests_kept`
- `totals`
- `stats`
- `finish_counts`
- `time`
- `system`
- `info`

The current `live` object is a compatibility projection of one request. Stage 1 must retain it while adding a bounded active-request collection. The frontend consumes `snapshot.live`, `snapshot.requests`, and `snapshot.totals`; JSON and SSE must expose the same shape.

Current live fields include state, busy, id, elapsed_s, prompt_tokens, prompt_processed, prompt_total, max_output_tokens, output_pieces, tok_s, phase, park, and cached_tokens. Any additive active-request element needs explicit tests and documentation before the frontend can depend on it.

## 2. Upstream observer contract

Upstream core v0.2.6 was independently verified at `203cd5b8bfc3abad74ba6df7aa7f948e7d214cfd`. It exposes observer/timing contracts but no built-in `/metrics`, `/monitor`, or Prometheus endpoint in the inspected source. The external dashboard remains the implementation.

Relevant event shape:

- `:start`: `id`, `prompt_tokens`, `limit`; emitted before slot acquisition.
- prompt `:progress`: `id`, `processed`, `total`; first progress is observer-visible evidence that the request is progressing.
- output `:progress` on core >= v0.2.4: `id`, `field`, `predicted_n`, `predicted_ms`; field maps to reasoning_content/content/tool_calls.
- `:finish`: authoritative usage, timings, finish reason, error information where present.
- `:resume` and `:checkpoint`: present in newer upstream references but currently ignored by Recorder.

Observers run on the request thread and must be quick. They must not raise into the engine. Cache lineage values are content-derived and optional; never fabricate `cache_session`, `cache_key`, `conversation_id`, or cold state.

## 3. Confirmed defects

### 3.1 Waiting request shown as live

`@queue.find { |e| e[:id] == @live_id } || @queue.first` allows the first queued request to become the live projection before any `:progress`. `:start` does not prove slot ownership. A request that is merely waiting can therefore render as busy/prefill.

Required behavior: a request becomes the compatibility `live` projection only after its first progress event. Before that, it belongs in a bounded active/request-tracking collection but is not falsely presented as live. Retain `live` as idle or the last genuinely progressing request according to the documented compatibility rule.

### 3.2 Missing cache usage becomes false zero

`handle_finish` currently uses `observed_cached_tokens || 0`, and `handle_engine_lost` records zero. The frontend treats numeric zero as a cold row. Missing usage and engine loss are not observations of zero cache tokens.

Required behavior: preserve `nil` for unknown cached usage in history/live projections. Increment cumulative `cold_cache_total` only when a numeric zero is explicitly observed in usage details or legacy `timings.cache_n`. Existing cumulative-counter tests must remain intact.

### 3.3 Timing and resume/checkpoint handling

Current code treats output pieces as progress events and uses final timings only at finish. Stage 1 must map live `predicted_n`/`predicted_ms` explicitly where available and handle resume/checkpoint observations without treating them as completion or cache identity. Avoid renaming pieces as tokens; retain honest output-piece semantics unless authoritative token counts are available.

### 3.4 Bounded memory and shutdown

The in-flight pool is bounded at 64 entries. Preserve the bound and warning behavior. `close` must continue to flush pending in-flight requests as `engine_lost` rather than dropping them, without creating false cold-cache observations.

## 4. Test strategy

TDD RED first, then GREEN. Required Ruby coverage:

1. `:start` for request A does not make A live before `:progress`.
2. A queued request B remains non-live while request A is progressing; snapshots expose bounded active tracking without changing the legacy `live` compatibility semantics incorrectly.
3. Missing usage on `:finish` leaves `cached_tokens: nil`.
4. Explicit numeric zero in usage or `timings.cache_n` increments `cold_cache_total` once.
5. `engine_lost` leaves cached usage unknown and does not increment cold-cache total.
6. `predicted_n`/`predicted_ms` produce honest live/final timing fields.
7. `:resume` and `:checkpoint` are accepted or explicitly ignored without raising, fabricating identity, or turning into finish.
8. JSON and SSE payload keys remain identical.
9. Close flushes all pending requests as `engine_lost` and preserves totals/counts honestly.

Run Ruby tests through Docker `ruby:3.3`, not the host. The current image lacks project Rack dependencies; if dependency installation remains blocked, report the blocker rather than claiming success.

## 5. Out of scope

- Loop-guard badge correlation.
- Settings batch atomicity.
- Auto-update work.
- PR #30 documentation reconciliation.
- New core metrics endpoint.
- NemoChonk compatibility.
- Deployment or live-engine verification.

## 6. Planning requirement

This research is not an implementation plan. The next formal step is `gsd-plan-phase`, producing a decision-complete `13-PLAN.md` with exact files, acceptance criteria, RED/GREEN commands, and no hidden scope expansion. Only after that plan is approved should a serial execution child on `omniroute/combo-coding-local` run in the isolated worktree.