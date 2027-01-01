---
phase: 13-recorder-live-contract
plan: 13-01
type: plan
wave: 1
depends_on: []
files_modified:
  - lib/citri/dashboard/recorder.rb
  - test/test_helper.rb
  - test/recorder_test.rb
  - test/sse_test.rb
  - frontend/src/lib/derive.js
  - frontend/src/lib/LiveView.svelte
  - frontend/test/derive-hf18.test.js
  - frontend/test/derive.test.js
  - README.md
  - CHANGELOG.md
autonomous: true
requirements: [STAGE1-1, STAGE1-2, STAGE1-3, STAGE1-4, STAGE1-5, STAGE1-6, STAGE1-7]
---

# Phase 13 — Recorder/live contract correction : PLAN

Worktree: `/root/workspace/citri-project/citri-dashboard/.worktrees/recorder-live-contract`
Branch: `feat/recorder-live-contract` (base `8e0905e5becdf01af518f7f99491a08669689119`).
Sources of truth: `13-CONTEXT.md`, `13-RESEARCH.md`, `AGENTS.md`.

This plan writes **no production code itself**. It locks the exact file-level
changes, behavior contracts, RED/GREEN tests and commands so an execution child
can implement without asking questions.

## Requirements traceability

The frontmatter `requirements` IDs are defined here against the 13-CONTEXT.md
"Stage 1 scope" bullets (requirement IDs are phase-local, not in
`.planning/REQUIREMENTS.md`):

| ID | Requirement (13-CONTEXT.md Stage 1 scope) | Tasks |
|----|-------------------------------------------|-------|
| STAGE1-1 | Add additive active-request tracking while retaining the existing `live` compatibility field. | 13-01, 13-03, 13-05, 13-08 |
| STAGE1-2 | Remove the pre-progress FIFO misidentification (`\|\| @queue.first`). | 13-01 |
| STAGE1-3 | Preserve bounded memory and the existing shutdown `engine_lost` behavior. | 13-01, 13-03, 13-07 |
| STAGE1-4 | Preserve unknown cache measurements as `nil`; increment cumulative cold-cache count only for explicit observed zero. | 13-02, 13-07, 13-08 |
| STAGE1-5 | Handle live and final timing fields explicitly (`predicted_n`/`predicted_ms`; `output_pieces` never presented as tokens). | 13-03, 13-06, 13-08 |
| STAGE1-6 | Consume `:resume`/`:checkpoint` observations without inventing cache-session identity. | 13-04 |
| STAGE1-7 | Keep JSON and SSE snapshot shape parity (and the focused regression tests from context bullet 7, carried by the RED/green tests of 13-01..13-07). | 13-05, 13-01..13-07 |

## <objective>

Correct the Recorder/live observability contract (Stage 1) without expanding
scope:

1. Additive, bounded active-request tracking while keeping the existing `live`
   compatibility field. A request becomes live only after its first `:progress`;
   the `|| @queue.first` FIFO fallback is removed so a waiting request is never
   rendered busy/prefill.
2. Cache honesty: unknown cached usage stays `nil` in history/live rows (no
   `|| 0` on finish/error/engine_lost paths). `totals.cold_cache_total`
   increments only for an explicitly observed numeric zero
   (`usage.prompt_tokens_details.cached_tokens` or legacy `timings.cache_n`);
   `engine_lost` rows never count as cold.
3. Timing: `predicted_n`/`predicted_ms` mapped explicitly on the live and active
   views (final view already maps them to `output_tokens`/`decode_ms`);
   `output_pieces` are never renamed or presented as tokens (backend field name
   unchanged; frontend copy reverted from "tokens" to "pieces").
4. `:resume` and `:checkpoint` events are accepted and explicitly ignored: no
   raise, no finish, no fabricated cache identity
   (`cache_session`/`cache_key`/`conversation_id`).
5. JSON (`/metrics`) and SSE (`/metrics/stream`) payload key parity.
6. `IN_FLIGHT_LIMIT` bound and `close()` flush of pending requests as
   `engine_lost` preserved.
7. TDD for every task: RED test first (must fail for the right reason), then
   GREEN implementation.

Non-goals (scope fences, must remain untouched): loop-guard work, settings
persistence, auto-update, PR #30 documentation reconciliation, new core metrics
endpoint, NemoChonk, deploy/live verification/push/PR/merge/tag/release.

## Locked design decisions (do not re-open)

- **Top-level snapshot key `active`** (array of active-request rows). Additive;
  all existing top-level keys are retained in place. Produced inside
  `Recorder#snapshot` under the existing mutex, from `@queue` (already bounded
  at `IN_FLIGHT_LIMIT = 64`), FIFO arrival order.
- **Active row keys (exact, sorted)**: `cached_tokens, elapsed_s, id,
  max_output_tokens, output_pieces, park, phase, progressing,
  prompt_processed, prompt_tokens, prompt_total, state, tok_s` (task 13-03 adds
  `predicted_ms, predicted_n`). No `busy` key, no internal fields
  (`started_at`, `wall_time`, `prefill_t0`, `prefill_base`, `cache_key`,
  `conversation_id`, `total`, `processed`).
- **`progressing` boolean**: `false` after `:start`, flips `true` at the first
  accepted `:progress` for that tracked entry, never flips back.
- **Live compatibility rule**: `live` is built from the tracked entry whose
  `id == @live_id` **only if** that entry exists and `progressing` is true.
  `@live_id` is set on every accepted `:progress` (unchanged) and cleared when
  that request finishes (unchanged). Otherwise `live` is `IDLE_LIVE` merged with
  `prompt_tokens: @last_prompt_tokens` (unchanged idle shape). The
  `|| @queue.first` fallback line is deleted, not replaced.
- **Eviction**: unchanged (`@queue.find { |e| e[:id] != @live_id } ||
  @queue.first`, warn once on `@evict_warned`). No warn/behaviour change.
- **`cached_tokens`**: history rows carry the observed value or `nil`. `nil`
  means "not observed", never 0. `totals.cached_tokens` is the cumulative sum of
  observed values: a `nil` row adds `0` to the running sum
  (`@totals[:cached_tokens] += (cached_tokens || 0)`), and this must be stated
  in the summary.
- **`prefill_tok_s`**: computed exactly as today but unknown cached usage is
  treated as `0` **inside the rate calculation only**:
  `(prompt_tokens - (cached_tokens || 0)) / (prompt_ms / 1000.0)`. The row's
  `cached_tokens` stays `nil`.
- **`compute_cache_cause`**: nil-safe — early `return nil` only when
  `cached_tokens.is_a?(Integer) && cached_tokens > 0`; prior-hit checks only
  when `prior[:cached_tokens].is_a?(Integer) && prior[:cached_tokens] > 0`.
  Lineage causes (`key_changed`, `cold_start`, `prefix_diverged`) still apply
  when the measurement is `nil` (existing tests lock this).
- **`predicted_n` / `predicted_ms`**: live + active rows expose
  `predicted_n` (Integer >= 0 or nil) and `predicted_ms` (finite Numeric >= 0,
  rounded to 2 decimals, or nil). Fed only by decode `:progress` fields
  (`fields.key?(:field)` branch); absent or invalid values keep the previous
  value; never derived from `output_pieces`. Final history row mapping stays
  `timings[:predicted_n] -> output_tokens`, `timings[:predicted_ms] ->
  decode_ms` (no key changes to history rows).
- **`output_tokens` / `decode_ms` / `output_pieces`**: unchanged
  (`output_tokens` stays 0 when `timings.predicted_n` is absent — locked by
  existing tests; `output_pieces` keeps its name on the wire).
- **`:resume` / `:checkpoint`**: explicit no-op branches in `Recorder#record`
  (`when :resume, :checkpoint then nil` with a comment). No entry mutation, no
  finish, no cache identity, no new keys. `@version` bump and broadcast in
  `record` stay unconditional (unchanged code path). **Locked interpretation**:
  "map resume/checkpoint observations" in 13-CONTEXT.md is interpreted as
  "consume without fabricating identity"; upstream exposes no field to map
  today, so explicit ignore is the honest behavior.
- **`close()`**: unchanged flow — sets `@closing`, drains `@queue` through
  `handle_engine_lost`, clears `@live_id`. After `close`, `snapshot[:active]`
  is `[]` (derived from `@queue`) and `snapshot[:live]` is idle.
- **Frontend**: no UI/feature changes; only the decode copy that presents
  `output_pieces` as "tokens" is corrected back to "pieces" (reverts HF18 copy
  in `decodeInfo` and the LiveView decode row suffix). `isColdRow` already
  requires a numeric `0`, so `null` renders as non-cold / `—` with no change.
  The frontend does **not** consume `snapshot.active` in this phase.

## Verification environment (mandatory)

- No Ruby on this host. Ruby tests run **only** inside Docker `ruby:3.3`.
- Dependency install failure (rubygems timeout, no network) is a **blocker**:
  stop that task, report it, never fall back to host Ruby, never claim a test
  passed without running it.
- Single test file (RED/GREEN):

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/recorder-live-contract:/src \
  -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/recorder_test.rb"
```

- Single test name: append `-n '/test_name_pattern/'` to the `ruby` invocation.
- Full Ruby suite:

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/recorder-live-contract:/src \
  -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

- Frontend tests need no install (`node --test` runs pure JS, no `node_modules`):

```bash
cd /root/workspace/citri-project/citri-dashboard/.worktrees/recorder-live-contract/frontend && npm test
```

  If `node`/`npm` is unavailable, report it as a blocker for the frontend task
  (never claim green). `npm run build` is **not** a gate of this plan — do not
  invent a green build claim; if `node_modules` is absent, note it in the
  summary.

## <tasks>

### Task 13-01 — `active` collection + remove pre-progress FIFO live fallback

- **id**: 13-01
- **type**: tdd
- **files**: `test/test_helper.rb`, `test/recorder_test.rb`, `test/sse_test.rb`,
  `lib/citri/dashboard/recorder.rb`

**RED (tests first):**

1. `test/test_helper.rb`:
   - Replace the unsorted `TOP_LEVEL_KEYS` (currently
     `%i[engine live requests requests_kept totals stats finish_counts time system info]`)
     with the sorted frozen list:
     `TOP_LEVEL_KEYS = %i[active engine finish_counts info live requests requests_kept stats system time totals].sort.freeze`.
     (Only `ENTRY_KEYS`/`LIVE_KEYS`/`TOTALS_KEYS` were sorted today; this makes
     `TOP_LEVEL_KEYS` sorted too, which requires the `recorder_test.rb:151`
     update listed in step 3.)
   - Add `ACTIVE_KEYS = %i[cached_tokens elapsed_s id max_output_tokens
     output_pieces park phase progressing prompt_processed prompt_tokens
     prompt_total state tok_s].sort.freeze`.
2. `test/recorder_test.rb` — add:
   - `test_start_without_progress_tracks_active_but_keeps_live_idle`:
     `:start` A (`prompt_tokens: 1234, limit: 512`) → `snap[:live]` is idle
     (`state 'idle'`, `busy false`, `id nil`, `prompt_tokens 0`, `elapsed_s 0.0`,
     `max_output_tokens nil`, `park nil`, `cached_tokens nil`); `snap[:active]`
     has exactly one row with `ACTIVE_KEYS`, `id ID_A`, `state 'prefill'`,
     `phase 'prefill'`, `progressing false`, `prompt_tokens 1234`,
     `prompt_processed 0`, `prompt_total 1234`, `max_output_tokens 512`,
     `output_pieces 0`, `tok_s 0.0`, `park nil`, `cached_tokens nil`,
     `elapsed_s 0.0`. Advance mono 1.5 s → row `elapsed_s` 1.5, live still idle
     and not busy.
   - `test_waiting_request_never_becomes_live_before_first_progress`:
     `:start` A, `:start` B, `:progress` A (`processed: 50, total: 100`) →
     `live[:id] == ID_A`, `active.map { |r| r[:id] } == [ID_A, ID_B]`,
     `active[0][:progressing] true`, `active[1][:progressing] false`;
     `:finish` A → `live` is idle (`state 'idle'`, `id nil`), `active` has only
     the B row (`progressing false`); `:finish` B → `active == []`, live idle.
   - `test_interleaved_progress_moves_live_to_last_progressing_request`:
     `:start` A, `:start` B, `:progress` A → live A; `:progress` B → live B;
     `:progress` A again → live A; both active rows `progressing true`;
     `active` stays in arrival order `[ID_A, ID_B]`.
   - `test_bounded_active_matches_in_flight_bound_and_is_copied`: wrap the
     `IN_FLIGHT_LIMIT + 40` start loop in `quiet do ... end` (matching
     `test_in_flight_pool_is_bounded` style; 104 starts trigger the warn-once
     eviction). Then `snap[:active].size ==
     Recorder::IN_FLIGHT_LIMIT`, every row `progressing false`, live idle;
     mutating `snap[:active].first[:state]` and `snap[:active].clear` does not
     affect the next snapshot.
3. `test/recorder_test.rb` — update existing tests that pin the removed
   fallback (rewrite, never delete coverage):
   - `test/recorder_test.rb:151` (in
     `test_finish_records_entry_totals_stats_counts_and_resets_live`): change
     `assert_equal TOP_LEVEL_KEYS, snap.keys` to
     `assert_equal TOP_LEVEL_KEYS, snap.keys.sort` (matching `sse_test.rb:108`
     style; the constant is now sorted).
   - `test_start_sets_live_prefill_state` → replaced by
     `test_start_without_progress_tracks_active_but_keeps_live_idle` above.
   - `test_unknown_ids_duplicate_finish_and_progress_after_finish_ignored`
     (currently asserts `live[:id] == ID_A` after start A + unknown progress B):
     assert live idle / `id nil` after the unknown progress, and `active` still
     holds the A row with `progressing false`.
   - `test_queued_start_does_not_replace_live_processing_request`: after A
     finishes, assert `live` is idle (`id nil`, `state 'idle'`) — not B — and
     `active` still contains the B row with `progressing false`; after B
     finishes, live idle and `active == []`.
   - `test_poisoned_fields_are_whitelisted_sanitized_and_capped`: the first
     `live` assertions after `:start` move to the `active` row (sanitized id,
     `prompt_tokens 0`, `max_output_tokens nil`, `progressing false`) and live
     stays idle; assertions after `:progress` on `live` stay as they are.
   - In that same test (~line 792), rewrite the stale comment
     `"No :progress yet: live falls back to the oldest queued request ('inf')"`
     to `"no :progress yet: live stays idle; the request sits in active with progressing false"`
     (it becomes false under the new contract).
   - Verify `test_live_cached_tokens_is_nil_then_prefill_base` still holds
     unchanged (idle live has `cached_tokens nil`; after progress the live row
     carries `prefill_base`).
4. `test/sse_test.rb` — `test_slow_subscriber_does_not_block_observer`
   currently emits only `:start` then asserts `snapshot[:live][:state] ==
   'prefill'`: change the assertion to the new contract (`live` idle,
   `snapshot[:active].first[:state] == 'prefill'`, `progressing false`).

**GREEN (implementation, `lib/citri/dashboard/recorder.rb`):**

1. `handle_start`: add `progressing: false` to the pushed entry hash (keep all
   other fields and the eviction block verbatim).
2. `handle_progress`: at the point where `@live_id = short_id` is set, also set
   `entry[:progressing] = true` (first accepted `:progress` marks progression,
   including the prefill-after-decode early-return path). Keep the rest of the
   method unchanged.
3. `snapshot`: replace
   `queued = @queue.find { |e| e[:id] == @live_id } || @queue.first` with
   `queued = @live_id ? @queue.find { |e| e[:id] == @live_id } : nil` and
   `queued = nil if queued && !queued[:progressing]`; build
   `active_rows = @queue.map { |e| active_row(e, now) }` inside the lock.
   Keep `active = queued && queued.dup`, `kept`, `entries`, `totals`,
   `last_prompt` capture unchanged. Add `active: active_rows,` to the returned
   hash next to `live:`.
4. Add private `active_row(entry, now)` returning a fresh hash with exactly
   `ACTIVE_KEYS`:
   - `id`, `state`, `phase`, `progressing: entry[:progressing] == true`,
     `elapsed_s: (now - entry[:started_at]).round(3)`,
     `prompt_tokens`, `prompt_processed: entry[:processed]`,
     `prompt_total: entry[:total]`, `max_output_tokens`,
     `output_pieces`, `park`, `cached_tokens: entry[:prefill_base]`,
     `tok_s: live_tok_s(entry, now)`.
5. Extract `live_tok_s(entry, now)` from `build_live` (decode → `nil`; prefill
   with `prefill_t0` and `now > prefill_t0` → `((processed - prefill_base) /
   (now - prefill_t0)).round(2)`; else `0.0`) and use it from both
   `build_live` and `active_row`. `build_live` output keys and values stay
   unchanged.

**Verify**: RED command before implementation (new tests fail; updated tests
fail on the old behavior), then GREEN command, then full suite.

**Acceptance criteria**:
- `snapshot` top-level keys equal `TOP_LEVEL_KEYS` (with `active`).
- A request is never `live` before its first `:progress`.
- `active` rows match `ACTIVE_KEYS`, are bounded by `IN_FLIGHT_LIMIT`, and are
  copies (snapshot tampering cannot mutate recorder state).
- No occurrence of `|| @queue.first` in `snapshot`.
- All tests pass in Docker `ruby:3.3` (RED then GREEN observed).

---

### Task 13-02 — Cache honesty: `nil` vs explicit zero

- **id**: 13-02
- **type**: tdd
- **files**: `test/recorder_test.rb`, `lib/citri/dashboard/recorder.rb`

**RED (tests first, in `test/recorder_test.rb`):**

- `test_missing_usage_on_finish_keeps_cached_tokens_nil`: `:start` (prompt 10) →
  `:finish { finish: 'error' }` → `entry[:cached_tokens].nil?`,
  `totals[:cached_tokens] == 0`, `totals[:cold_cache_total] == 0`.
- `test_missing_cached_details_keeps_nil`: `usage: { prompt_tokens: 10 }`
  (no `prompt_tokens_details`) → `entry[:cached_tokens].nil?`,
  `totals[:cached_tokens] == 0`, `cold_cache_total == 0`; also
  `usage: { prompt_tokens_details: { cached_tokens: '0' } }` → nil.
- `test_explicit_zero_usage_and_cache_n_increment_cold_total_once`:
  `cached_tokens: 0` → entry 0, `cold_cache_total == 1`; `timings: { cache_n: 0 }`
  → `cold_cache_total == 2`; `cached_tokens: 5` → entry 5, counter unchanged,
  `totals[:cached_tokens] == 5`.
- `test_prefill_rate_treats_unknown_cached_as_zero_without_faking_the_row`:
  `timings: { prompt_ms: 100.0 }`, `prompt_tokens: 10`, no usage →
  `entry[:cached_tokens].nil?` and `entry[:prefill_tok_s]` ≈ `100.0`.
- `test_cache_cause_handles_nil_cached_tokens_with_lineage`:
  keyed request (`cache_key: 'k'`) with no usage → `cache_cause == 'key_changed'`;
  hit row (`cached_tokens: 100`) then a `nil`-measurement row on the same key →
  `'prefix_diverged'`; prior `nil` row then `cached_tokens: 0` on a
  `cache_session` → `'cold_start'`.
- `test_engine_lost_keeps_cached_unknown_and_never_counts_cold`: pending request
  → `close` → `entry[:finish] == 'engine_lost'`,
  `entry[:cached_tokens].nil?`, `totals[:cached_tokens] == 0`,
  `totals[:cold_cache_total] == 0`.
- Update existing assertions to the new contract:
  - `test_error_finish_before_prompt_records_zero_rates_and_error_class`:
    `assert_nil entry[:cached_tokens]`.
  - `test_error_finish_after_partial_decode_keeps_partial_counters`:
    `assert_nil entry[:cached_tokens]`.
  - `test_close_with_active_request_appends_engine_lost_entry`:
    `assert_nil entry[:cached_tokens]`.
  - `test_cold_cache_total_accumulates_only_observed_zero_cache_usage`: comment
    updated ("engine_lost row keeps cached_tokens unknown"), assert
    `rec.snapshot[:requests].first[:cached_tokens].nil?`; counter stays 2.
  - Confirm `test_optional_cache_fields_surface_when_present` (k1, k5: nil
    measurement + `cache_session` → `cold_start`) and
    `test_superseded_start_keeps_both_requests_when_finishes_arrive`
    (`totals[:cached_tokens] == 20` with one nil row) pass unchanged.

**GREEN (implementation, `lib/citri/dashboard/recorder.rb`):**

1. `handle_finish`: `cached_tokens = observed_cached_tokens` (delete `|| 0`);
   keep `@totals[:cold_cache_total] += 1 if observed_cached_tokens == 0`
   (integer-zero equality only).
2. `handle_finish` totals: `@totals[:cached_tokens] += (cached_tokens || 0)`.
3. `handle_finish` rate:
   `prefill_tok_s = prompt_ms > 0 ? ((prompt_tokens - (cached_tokens || 0)) / (prompt_ms / 1000.0)).round(2) : 0.0`.
4. `compute_cache_cause` nil guards:
   `return nil if cached_tokens.is_a?(Integer) && cached_tokens > 0`;
   both prior checks become
   `prior && prior[:cached_tokens].is_a?(Integer) && prior[:cached_tokens] > 0`.
5. `handle_engine_lost`: `cached_tokens: nil` (does not touch
   `totals[:cached_tokens]` or `cold_cache_total`; keep the rest of that method
   unchanged).
6. `build_live` / `active_row` `cached_tokens` remain `entry[:prefill_base]`
   (already `nil` before the first prefill progress).

**Verify**: RED then GREEN via the Docker command, then full suite.

**Acceptance criteria**:
- No `|| 0` remains on any cached-usage path (grep `cached_tokens` in
  `recorder.rb` shows only intentional uses).
- Missing/engine_lost cached usage is `nil` in history rows and never
  increments `cold_cache_total`; explicit numeric zero increments it exactly
  once per request.
- `totals[:cached_tokens]` never raises on `nil` rows and equals the sum of
  observed values.
- `prefill_tok_s` contract unchanged for existing tests.

---

### Task 13-03 — Explicit `predicted_n` / `predicted_ms` mapping (live, active, final)

- **id**: 13-03
- **type**: tdd
- **files**: `test/test_helper.rb`, `test/recorder_test.rb`,
  `lib/citri/dashboard/recorder.rb`

**RED (tests first):**

1. `test/test_helper.rb`:
   - `LIVE_KEYS` gains `:predicted_ms, :predicted_n` (sorted).
   - `ACTIVE_KEYS` gains `:predicted_ms, :predicted_n` (sorted).
2. `test/recorder_test.rb` — add:
   - `test_decode_progress_maps_predicted_n_and_predicted_ms`: `:start` A,
     prefill `:progress { processed: 100, total: 100 }` → `live[:predicted_n]`
     nil, `live[:predicted_ms]` nil; decode `:progress { id: A, field: :content,
     predicted_n: 12, predicted_ms: 340.5 }` → `live[:predicted_n] == 12`,
     `live[:predicted_ms] == 340.5`, `live[:output_pieces] == 1`,
     `live.keys.sort == LIVE_KEYS`; the matching `active` row carries the same
     `predicted_n`/`predicted_ms` and `progressing true`; a second decode
     progress `{ predicted_n: 20, predicted_ms: 610.256 }` updates to `20` and
     `610.26` (2-decimal rounding); an idle snapshot (after finish) has both
     keys `nil`.
   - `test_invalid_predicted_fields_keep_previous_values`: decode progress with
     `predicted_n: '12', predicted_ms: Float::NAN` leaves both `nil`;
     after a valid `(12, 340.5)`, a later decode progress without those keys
     (or with `predicted_n: -1`, `predicted_ms: Float::INFINITY`) keeps
     `12` / `340.5`.
   - `test_final_entry_still_maps_predicted_n_and_predicted_ms_into_output_tokens_and_decode_ms`:
     `timings: { predicted_n: 42, predicted_ms: 1000.0 }` → `entry[:output_tokens]
     == 42`, `entry[:decode_ms]` ≈ `1000.0`; `timings` absent → `output_tokens 0`,
     `decode_ms 0.0`; `predicted_n: 'x'`, `predicted_ms: Float::INFINITY` → `0`
     and `0.0` (no rename of `output_pieces`, no new entry keys — `ENTRY_KEYS`
     unchanged).
   - Existing `test_decode_progress_maps_field_to_phase_and_counts_pieces`
     already asserts `assert_equal LIVE_KEYS, live.keys.sort`; update its
     expectations only if needed for the two new keys (it should pass as-is).

**GREEN (implementation, `lib/citri/dashboard/recorder.rb`):**

1. `IDLE_LIVE`: add `predicted_n: nil, predicted_ms: nil`.
2. `handle_start` entry hash: add `predicted_n: nil, predicted_ms: nil`.
3. `handle_progress` decode branch (`fields.key?(:field)`): before/after
   `entry[:output_pieces] += 1`,
   - `pn = fields[:predicted_n]`; `entry[:predicted_n] = pn if pn.is_a?(Integer) && pn >= 0`
   - `pm = fields[:predicted_ms]`; `entry[:predicted_ms] = pm.to_f.round(2) if pm.is_a?(Numeric) && pm.finite? && pm >= 0`
   Never touch `output_pieces` semantics; never derive tokens from pieces.
4. `build_live` and `active_row`: add `predicted_n: active[:predicted_n]` /
   `predicted_ms: active[:predicted_ms]` (from the entry).
5. `handle_finish`: no key changes.

**Verify**: RED then GREEN via Docker, then full suite.

**Acceptance criteria**:
- `live` and `active` rows expose `predicted_n`/`predicted_ms` per the rules,
  `nil` until observed, valid-only updates.
- History row keys remain exactly `ENTRY_KEYS`; `output_pieces` is untouched in
  name and in `decodeInfo` data source.
- All tests green in Docker `ruby:3.3`.

---

### Task 13-04 — `:resume` and `:checkpoint` accepted and explicitly ignored

- **id**: 13-04
- **type**: characterization (contract-lock, expected green before the explicit branch)
- **files**: `test/recorder_test.rb`, `lib/citri/dashboard/recorder.rb`

**RED (characterization — expected green before change):**

`Recorder#record` has no `else` branch and no warn/raise for unknown events:
`:resume`/`:checkpoint` are already silent no-ops today, so every assertion
below passes against unmodified code. Run the test BEFORE the GREEN change,
observe it already passes, and record in the SUMMARY:
`"RED not observable: fall-through already ignores :resume/:checkpoint; the when branch converts implicit to explicit handling"`.
Do not force a fake RED; the GREEN step is the explicit-branch diff only.

- `test_resume_and_checkpoint_events_are_ignored_without_raising_or_fabricating_identity`:
  `:start` A (no cache fields), `:progress { id: A, processed: 100, total: 100 }`
  (live A, `park nil`), then inside `quiet`-style stderr capture
  (use `StringIO` on `$stderr` like `quiet` does):
  `engine.emit(:resume, { id: ID_A, cache_session: 7, cache_key: 'k',
  conversation_id: 'c', usage: { prompt_tokens: 1 } })` and
  `engine.emit(:checkpoint, { id: ID_A, cache_session: 7, cache_key: 'k',
  conversation_id: 'c' })` and `engine.emit(:resume, { id: 'unknown' })`:
  - `$stderr` output empty (no `observer failed` warning — proves explicit
    handling, not a rescued exception).
  - `snap[:requests_kept] == 0`, `snap[:finish_counts] == {}` (never a finish).
  - `live[:id] == ID_A`, `live[:park].nil?`.
  - `active` row for A still has `park nil` and `ACTIVE_KEYS`.
  - After `:finish { id: ID_A, finish: 'stop' }`:
    `entry[:cache_key].nil?`, `entry[:conversation_id].nil?`,
    `entry[:cache_session].nil?` (no identity fabrication).
- Existing `rec.record(:bogus_event, { id: 'x' })` coverage stays.

**GREEN (implementation, `lib/citri/dashboard/recorder.rb`):**

- In `record`'s `case event`, add
  `when :resume, :checkpoint then nil # accepted, explicitly ignored: no state change, no cache identity, never a finish`
  (do not change the `@version += 1` / broadcast lines; `handle_*` methods for
  these events are **not** added).

**Verify**: RED then GREEN via Docker, then full suite.

**Acceptance criteria**:
- No warning, no raise, no state change, no finish, no cache identity from
  `:resume` / `:checkpoint`.
- No live/active/entry keys added.

---

### Task 13-05 — JSON/SSE payload key parity test

- **id**: 13-05
- **type**: characterization (contract-lock; expected green after 13-01..13-03)
- **files**: `test/sse_test.rb` (test-only; production change only if the test
  exposes a real divergence)

**RED (tests first, in `test/sse_test.rb`):**

- `test_metrics_json_and_sse_snapshot_have_identical_key_shape`:
  `middleware = Middleware.new(@inner, @engine, keepalive_interval: 15.0)`.
  Emit a representative state: `:start` ID, `:progress { processed: 100,
  total: 100 }`, `:progress { field: :content, predicted_n: 12, predicted_ms:
  340.5 }`, `:start` a second waiting id (so `active` has 2 rows with different
  `progressing`), then `:finish` a third request (so `requests` has a row and
  `totals`/`finish_counts`/`stats` are populated). Emit all events BEFORE
  `middleware.call(env_for('/metrics/stream'))`; the first `event: snapshot`
  frame is the initial write (with `FakeStream(limit: 2)` only the retry +
  initial snapshot frames survive, so the representative state must be present
  before the SSE body starts). If the test passes immediately, record
  `"RED not observable: both /metrics and SSE call @recorder.snapshot"` in the
  SUMMARY.
  - `json = JSON.parse(read_body(middleware.call(env_for('/metrics'))[2]))`.
  - Run the SSE body with `::FakeStream.new(limit: 2)` and parse the first
    `event: snapshot` frame (`sse = JSON.parse(frame.lines[1].sub('data: ', '').strip)`).
  - Assert top-level keys equal (`TOP_LEVEL_KEYS.map(&:to_sym).sort`) for both,
    then assert deep key-shape equality with a helper
    `key_shape(obj)` (hash → `[key, key_shape(value)]` for `:time` excluded?
    No — exclude only volatile values, compare shapes: hash → sorted keys
    mapped to value shapes; array → shapes of elements, empty array → `[]`).
    Compare `key_shape(json.except('time', 'system'))` vs
    `key_shape(sse.except('time', 'system'))`, and additionally assert
    `key_shape(json['system']) == key_shape(sse['system'])`.
  - Assert `json['active']` and `sse['active']` are arrays whose element shapes
    equal `ACTIVE_KEYS`, and both `live` shapes equal `LIVE_KEYS`.

**GREEN**: no production change expected — both `/metrics` and SSE call
`@recorder.snapshot`. If RED fails, fix the producer (never weaken the test).

**Verify**: Docker command on `test/sse_test.rb`, then full suite.

**Acceptance criteria**:
- JSON and SSE snapshots have identical key shape (top level, `live`, `active`
  rows, `requests` rows, `totals`, `stats`, `system`, `info`).
- Existing SSE tests keep passing.

---

### Task 13-06 — Frontend: output pieces are never presented as tokens

- **id**: 13-06
- **type**: tdd
- **files**: `frontend/test/derive-hf18.test.js`, `frontend/test/derive.test.js`,
  `frontend/src/lib/derive.js`, `frontend/src/lib/LiveView.svelte`

**RED (tests first):**

1. `frontend/test/derive-hf18.test.js` — invert the HF18 copy assertions into
   the Phase 13 honest-copy contract (keep the file, update its header comment
   to reference Phase 13 replacing HF18's wording): `decodeInfo` text/aria and
   `progressbarAttrs` decode label/valuetext must contain `pieces` and must not
   contain `tokens` (4 tests: text, aria, both, progressbar).
2. `frontend/test/derive.test.js`:
   - `decodeInfo` test (around line 200): expected `text: '37 pieces / —'`,
     `aria: 'writing, 37 pieces, percentage unavailable'`, idle
     `'0 pieces / —'`; keep `pct: null`, `tok_s: EM_DASH`. Also flip the extra
     guard assert at ~line 206
     (`assert.ok(d.text.includes('tokens'), 'decode text uses "tokens" (HF18)')`)
     to `includes('pieces')` (or delete it; the inverted derive-hf18 tests
     already cover includes-style checks), and update the test title's "tokens"
     wording to "pieces".
   - `progressbarAttrs` decode expectations (around line 447): label and
     valuetext `'writing, 37 pieces, percentage unavailable'`.
3. Run `npm test` in `frontend/` → RED on those assertions.

**GREEN:**

1. `frontend/src/lib/derive.js` `decodeInfo`: text
   `` `${pieces === null ? EM_DASH : pieces} pieces / ${EM_DASH}` ``;
   aria `` `${label}, ${pieces === null ? EM_DASH : pieces} pieces, percentage unavailable` ``;
   update the comment above it (decode counts output pieces, not tokens).
2. `frontend/src/lib/LiveView.svelte` decode row `Counter` (line ~194): replace
   `` suffix={` tokens / ${EM_DASH}`} `` with
   `` suffix={` pieces / ${EM_DASH}`} ``. No other change in the component.
3. `frontend/test/live.test.js` and other source-regex tests must still pass
   (no `tokens` regex on the decode suffix in them today — verify).

**Verify**: `cd frontend && npm test` (node only). If `node` is missing, report
blocker.

**Acceptance criteria**:
- No UI copy presents `output_pieces` as tokens; `prefillInfo` "tokens" copy
  (genuine prompt tokens) is unchanged.
- Frontend tests green.

---

### Task 13-07 — `close()` flush regression (pending → engine_lost, unknown cache)

- **id**: 13-07
- **type**: characterization (expected green after 13-01 + 13-02)
- **files**: `test/recorder_test.rb` (implementation only if a real gap is found)

**RED (expected-green characterization):**

This task runs after 13-01 and 13-02, so `snapshot[:active]` and `nil` cache
semantics already exist and the new assertions may pass immediately. Run these
tests BEFORE any 13-07 implementation change (none expected) and record in the
SUMMARY either the failing assertion (a real gap) or
`"RED not observable: contract already satisfied by 13-01/13-02"` — never force
a fake RED.

- `test_close_flushes_pending_active_requests_with_unknown_cache`:
  `:start` A + `:progress` A (`processed: 50, total: 100`), `:start` B
  (waiting), `:start` C; `close` (inside `quiet`):
  - `snap[:requests_kept] == 3`, `finish_counts == { 'engine_lost' => 3 }`,
    newest-first ids `[C, B, A]`.
  - Every row: `finish 'engine_lost'`, `error_class 'EngineLost'`,
    `cached_tokens nil`, `output_tokens 0`, `prompt_ms 0.0`, `decode_ms 0.0`,
    `drafts_offered 0`, `drafts_accepted 0`, keys `ENTRY_KEYS`.
  - `totals[:requests] == 3`, `totals[:cold_cache_total] == 0`,
    `totals[:cached_tokens] == 0`, `totals[:prompt_tokens]` equals the sum of
    the three started prompt_tokens.
  - `snap[:live]` idle (`state 'idle'`, `id nil`, `busy false`),
    `snap[:active] == []`.
  - Second `close` is a no-op: `requests_kept` still 3, no extra rows.
  - A late `:finish` for A after close adds nothing (`requests_kept` still 3) —
    the entry was already flushed out of `@queue`.
- `test_in_flight_pool_bound_preserved_with_active_tracking`: wrap the
  `IN_FLIGHT_LIMIT + 10` start loop, the `close` and the snapshots in
  `quiet do ... end` (the extra start over the bound triggers the warn-once
  eviction; matches `test_in_flight_pool_is_bounded` style). One start is
  followed by a `:progress` (progressing); assert `snap[:active].size ==
  IN_FLIGHT_LIMIT`, `close` yields exactly `IN_FLIGHT_LIMIT` `engine_lost`
  rows, each `cached_tokens nil`.
  - First test also keeps `close` inside `quiet`.

**GREEN**: expected to pass once 13-01/13-02 are in place. If it fails for a
real gap, fix `close`/`handle_engine_lost` only (never touch the
`IN_FLIGHT_LIMIT` bound, the warn-once eviction, or the flush contract).

**Verify**: run the new tests first (before any code change) and record the
outcome per the characterization note above, then run again after any fix.

**Acceptance criteria**:
- Close flush and bound behavior locked by tests; no false cold-cache
  observation from `engine_lost`; `snapshot[:active] == []` after close.

---

### Task 13-08 — Contract documentation (narrow) + CHANGELOG entry

- **id**: 13-08
- **type**: docs
- **files**: `README.md`, `CHANGELOG.md`

**Action** (no scope expansion; touch only the snapshot wire-schema bullets):

1. `README.md` "Wire schema (summary)" (lines ~273-294):
   - top-level keys list gains `active` (and `info`, `system` if not already
     listed — keep it accurate to `snapshot` keys);
   - new bullet `active`: bounded list (max 64) of in-flight requests
     (`id, state, phase, progressing, elapsed_s, prompt_tokens,
     prompt_processed, prompt_total, max_output_tokens, output_pieces, tok_s,
     park, cached_tokens, predicted_n, predicted_ms`); `progressing` is `false`
     until the first `:progress`;
   - `live` bullet: document that it is the last genuinely progressing request
     (never a pre-progress/queued request) and gains `predicted_n`/
     `predicted_ms`; `cached_tokens` may be `null`;
   - `requests` bullet: `cached_tokens` is `null` when not observed (never a
     fabricated `0`); `output_tokens` maps `timings.predicted_n`, `decode_ms`
     maps `timings.predicted_ms`; `output_pieces` (live/active) is a piece
     count, not a token count;
   - `totals` bullet: `cold_cache_total` counts only explicitly observed numeric
     zero (unchanged wording, keep it).
2. `CHANGELOG.md` under `## Unreleased`: add `### Added` / `### Changed` /
   `### Fixed` bullets for: additive `active` tracking with `progressing`,
   `live` no longer shows waiting requests, `cached_tokens` `null` when
   unobserved (cold counter unchanged), `predicted_n`/`predicted_ms` on live,
   `:resume`/`:checkpoint` ignored safely, decode copy says "pieces".

**Verify**: `git diff -- README.md CHANGELOG.md` shows only these bullets; no
other documentation reconciliation (PR #30 docs remain out of scope).

**Acceptance criteria**:
- README wire schema matches the implemented snapshot keys and null semantics.
- CHANGELOG has one `## Unreleased` entry set; no version bump.

## <verification>

Execution order: 13-01 → 13-02 → 13-03 → 13-04 → 13-05 → 13-07 (Ruby, serial,
each with RED then GREEN in Docker), then 13-06 (frontend `npm test`), then
13-08 (docs). Commit each task atomically with an explicit pathspec, e.g.
`git commit -m "fix(recorder): ..." -- lib/citri/dashboard/recorder.rb test/recorder_test.rb test/test_helper.rb test/sse_test.rb`.
Never commit outside the worktree, never push/PR/merge/tag.

1. RED evidence: for each `type: tdd` task, run the single-file Docker command
   before the implementation change and record the failing assertion names in
   the SUMMARY (a test that fails for the wrong reason — LoadError, typo,
   missing helper — is not RED; fix the test first). For `type:
   characterization` tasks (13-04, 13-05, 13-07) the contract may already
   hold: run the test before the change and record either the failing
   assertion or `"RED not observable: <reason>"` in the SUMMARY instead of
   forcing a fake RED.
2. GREEN evidence per task: same command, 0 failures.
3. Full Ruby suite (final gate, after all Ruby tasks):

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/recorder-live-contract:/src \
  -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

4. Frontend suite: `cd frontend && npm test` → 0 failures.
5. Static scope checks (git worktree):
   - `git -C <worktree> diff --stat 8e0905e` lists only: `recorder.rb`,
     `test_helper.rb`, `recorder_test.rb`, `sse_test.rb`, `derive.js`,
     `LiveView.svelte`, `derive-hf18.test.js`, `derive.test.js`, `README.md`,
     `CHANGELOG.md`, plus the `.planning/phases/13-recorder-live-contract/`
     artefacts.
   - `grep -n "cached_tokens" lib/citri/dashboard/recorder.rb` shows no `|| 0`
     on the finish/engine_lost row value.
   - `grep -n "@queue.first" lib/citri/dashboard/recorder.rb` shows it only in
     the eviction block, never in `snapshot`.
   - `grep -rn "resume\|checkpoint" lib/citri/dashboard/recorder.rb` shows the
     ignore branch.
6. Dependency-install failure (rubygems timeout / no network), missing Docker
   daemon, or missing `node` is a **blocker**: stop and report it; never run
   host Ruby; never claim a test passed without observed output.

## <success_criteria>

1. `snapshot` retains every existing top-level key and adds `active`; `live`
   keeps its compatibility shape and is idle (never a pre-progress request)
   before the first `:progress`. `|| @queue.first` is gone from `snapshot`.
2. `active` rows match `ACTIVE_KEYS`, are bounded by `IN_FLIGHT_LIMIT`, carry
   `progressing`, and come from `@queue` (no internal keys leaked, snapshot
   copies only).
3. History rows and `engine_lost` rows carry `cached_tokens: nil` when no cache
   measurement was observed; `totals.cold_cache_total` increments only for an
   explicitly observed numeric zero in `usage.prompt_tokens_details.cached_tokens`
   or `timings.cache_n`; `engine_lost` never counts as cold; `totals.cached_tokens`
   sums only observed values and never raises on `nil`.
4. `live`/`active` expose `predicted_n`/`predicted_ms` (valid-only updates,
   `nil` until observed); final rows map `timings.predicted_n` → `output_tokens`
   and `timings.predicted_ms` → `decode_ms`; `output_pieces` is never renamed or
   rendered as tokens (frontend copy says "pieces").
5. `:resume` and `:checkpoint` produce no warning, no raise, no state change, no
   finish, and no fabricated `cache_session`/`cache_key`/`conversation_id`.
6. `/metrics` JSON and `/metrics/stream` SSE snapshots have identical key shape
   (test-enforced deep shape parity).
7. `close()` still flushes every pending request as `engine_lost` with unknown
   cache, preserves the bound and idempotency, and leaves `active == []`.
8. Every `type: tdd` task has observed RED then GREEN; characterization tasks
   (13-04, 13-05, 13-07) record either a RED or an explicit "RED not
   observable" reason plus GREEN; full Ruby suite (Docker `ruby:3.3`) and
   frontend suite (`npm test`) pass; dependency-install failure was reported as
   a blocker rather than bypassed.
9. Scope fences respected: no loop-guard, settings, auto-update, PR #30 docs,
   core metrics endpoint, NemoChonk, deploy/push/PR/merge/tag/release changes;
   commits only touch the listed files inside the worktree.
