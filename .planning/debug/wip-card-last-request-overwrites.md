# Debug Session: wip-card-last-request-overwrites

---
status: root-cause-found
trigger: "PO: WIP card shows the LAST received request in queue, hiding the request being processed; proposes a bounded request pool with live = request being processed (e.g. array[0]). Diagnose only (no code fix, no commit)."
created: 2026-12-30T18:26:06+01:00
updated: 2026-12-30T18:26:06+01:00
---

## Current Focus

status: root-cause-found (diagnose-only complete; READ-ONLY on code, no commit/push)
hypothesis: CONFIRMED — `Recorder` models in-flight work as ONE `@active` hash (plus `@superseded` for history only). On citri-core >= 0.2.0, `:start` is emitted at request arrival BEFORE `running.synchronize` acquires the slot, so a queued arrival overwrites `@active` while the earlier request still holds the slot; `snapshot.live` then renders the last received request and `handle_progress` drops the processing request's progress.
test: Read-only FakeEngine repro (`ruby:3.3`, evidence E1) + code/version comparison of `kazuho/citri` v0.1.4, v0.2.0, v0.2.1, main.
expecting: `live.id == "cmpl-bbb"` immediately after `start B` while `cmpl-aaa` still emits `:progress`, and both requests eventually in history (proving `a214d1c` fixed history, not `live`).
next_action: PM/PO chooses the fix route (2-file hotfix in `recorder.rb` + `recorder_test.rb`; no frontend/router/upstream change) and dispatches the TDD fix; optionally confirm the exact citri-core gem version running on the cachyos GPU host (expected >= 0.2.0).

## Symptoms

expected: The WIP card shows the request actually holding the engine slot and its live prefill/decode progress; queued arrivals change only the queue indicator (lemon drops); every treated request still appears once in history/totals.
actual: When a second request arrives while an earlier one is processing, the WIP card switches to the last received request (B, `prefill`, `prompt_processed = 0`), hiding the slot-holding request A; A's `:progress` events are discarded until A's `:finish` appends it to history.
errors: `citri-server: superseding active request cmpl-aaa (awaiting its :finish)` on stderr (`lib/citri/dashboard/recorder.rb:217`); no exception, no 500.
timeline: Reproducible with citri-core >= 0.2.0 (Semaphore refactor, 2026-12-26) where `:start` moved before slot acquisition. Commit `a214d1c` (2026-12-28) added `@superseded` to preserve history/totals on overlapping starts but left `live = @active` (last `:start`).
reproduction: Deterministic event sequence via `FakeEngine#emit` (see Evidence E1); on a live box, send two concurrent `/v1/chat/completions` to a single-slot engine >= 0.2.0 while the first request is in prefill/decode.

## Decisive answer — citri-core `:start` emission timing

**Version-dependent. The answer flips at citri-core v0.2.0.**

| citri-core | `:start` timing | overlapping `:start` from one engine? |
|---|---|---|
| **v0.1.4** (`30c9da6`, 2026-12-22) | **INSIDE `SLOT.synchronize`**, i.e. at slot acquisition | No (single `Mutex`) |
| **v0.2.0** (`05e7467`, 2026-12-26), **v0.2.1** (`2cb10c3`), **main 0.2.4** (`3d90255`) | **BEFORE `running.synchronize`**, i.e. at request arrival / queued | Yes (one `:start` per arrived request while previous holds the slot) |

- v0.1.4: `https://github.com/kazuho/citri/blob/30c9da6220b851860c6f5ec7b3db3528c4962c25/lib/citri/open_ai.rb#L238-L274` — `SLOT.synchronize do` (:239) wraps `notify(:start, ...)` (:242), `complete(...)` (:255) and `notify(:finish, ...)` (:271) in `ensure`; `SLOT = Mutex.new` (:27), `def parallel = 1` (:168). Local identical copy: `/root/workspace/citri-project/citri-core/lib/citri/open_ai.rb:239-274` (HF25 commit `1b5562f`). Prior findings in `.planning/debug/queued-requests-missing-history.md:16` and `.planning/debug/wip-queue-frozen-progress.md:21` were correct **for 0.1.4** only.
- v0.2.0: `https://github.com/kazuho/citri/blob/05e746727118.../lib/citri/open_ai.rb#L305-L318` — `notify(:start, ...)` (:305) precedes `running.synchronize { complete(...) }` (:318); `def running = ... Semaphore.new(parallel)` (:212).
- v0.2.1 (local `.scratch/citri-up/lib/citri/open_ai.rb`, `VERSION = '0.2.1'`): `notify(:start, ...)` at :305, `running.synchronize { complete(...) }` at :318, `notify(:finish, ...)` in `ensure` at :334. Confirmed on upstream tag `v0.2.1` (`2cb10c3`).
- main 0.2.4: `https://github.com/kazuho/citri/blob/3d90255a53586825633ae15a8d636092e08f3abe/lib/citri/open_ai.rb#L152-L168` (observer contract: "on the request's thread, perhaps during its turn"), `:223` (`running = Semaphore.new(parallel)`), `:319` (`notify(:start)`), `:332` (`running.synchronize { complete(...) }`), `:348` (`notify(:finish)` in `ensure`, after slot release), `:358-364` (`notify` calls `observer.call(event, fields)`).
- Slot queue is FIFO by ticket acquisition, not by `:start`: `lib/citri/semaphore.rb:14-22` (`@queue << ticket; @changed.wait(@lock) until @queue.first.equal?(ticket) && @free >= count`). `:start` is emitted on the request thread before the call to `running.synchronize`, so thread preemption between those two lines can invert arrival order vs ticket order.
- All `:progress` events originate inside the slot: `Timings#start_prompt/advance_prompt/finish_prompt` (`open_ai.rb:49-67,90-93` main) are called by `complete` inside `running.synchronize`; decode progress is `notify(:progress, ...)` on the wrapped `emit` (`open_ai.rb:328` main / `:314` v0.2.1). Thus `:progress` is the only observer-visible proof that a request holds the slot.
- Dashboard bridge: `examples/config_muse.ru:19,24` → `lib/citri/dashboard/publisher.rb:12` → `lib/citri/dashboard/middleware.rb:26-29` (`Recorder.new(engine)`) → `lib/citri/dashboard/recorder.rb:85` (`engine.observe { |event, fields| record(event, fields) }`). README.md:3 / AGENTS.md:3 require `citri >= 0.1.4` and `recorder.rb:49` only checks `respond_to?(:observe)`, so the same dashboard accepts both 0.1.4 and >=0.2.0 engines.
- Consequence for `.planning/upstream-queue-issue.md` (PO-gated, unpublished): its premise (`:31`, `:49-68`) is 0.1.4's `SLOT.synchronize`. On >=0.2.0, `:start` already signals arrival and `Semaphore` already gives FIFO; an upstream ask for `queued` would be about exposing `Semaphore`'s `@queue.size`, not about instrumenting completion entry.

## Design questions A–E

**A. Does citri-core emit `:start` at arrival/queued or at slot acquisition (gem >= 0.1.4)?**
Both, depending on version: inside `SLOT.synchronize` at acquisition in v0.1.4 (`30c9da6:lib/citri/open_ai.rb#L239-L242`; local `citri-core/lib/citri/open_ai.rb:239-243`); at arrival before `running.synchronize` from v0.2.0 onward (`05e7467:lib/citri/open_ai.rb#L305-L318`, `2cb10c3` v0.2.1 `:305-L318`, `3d90255` main `:319-L332`; local `.scratch/citri-up/lib/citri/open_ai.rb:305-318`). The PO's WIP symptom can only be produced by the >=0.2.0 behavior (or a test FakeEngine emitting overlapping `:start`).

**B. Is `:start` arrival order identical to processing order — is `array[0]` the request being processed?**
Not strictly. `Semaphore#synchronize` (`kazuho/citri:lib/citri/semaphore.rb:14-22`) grants the slot in FIFO ticket order (order of entering `running.synchronize`), while `:start` is emitted earlier on the request thread (`open_ai.rb:319` vs `:332` main / `:305` vs `:318` v0.2.1). Preemption between those lines can invert the two orders. The only reliable observer signal for "processing" is the id of the most recent `:progress` (emitted solely inside `running.synchronize { complete(...) }` at `:332` / `:318`), until its `:finish` in `ensure` (`:348` / `:334`). Practical `live` rule: last-`:progress` entry still in the pool, falling back to the oldest `:start` entry (`pool[0]`) before the first `:progress` arrives — with a one-line `shortcut:` comment that `pool[0]` is a FIFO approximation of the slot holder until `:progress` disambiguates. `recorder.rb` cannot do better without an upstream slot-holder event.

**C. What is currently lost / overwritten for the hidden request?**
`lib/citri/dashboard/recorder.rb:77-78` (`@active`, `@superseded`), `:211-232` (`handle_start` moves old `@active` to `@superseded` and replaces `@active` with the new arrival), `:173` + `:195` + `:375-394` (`snapshot` builds `live` exclusively from `@active`), `:234-258` (`:239` drops `:progress` whose id != `@active[:id]`), `:260-326` (`:265-269` resolves `@active` or `@superseded.delete(id)`; `:314` appends `@history`, `:316-324` updates `@totals`), `:122-128` + `:331-353` (`close` flushes `@superseded` then `@active` as `engine_lost`). So A's live progress is hidden and frozen, but its finished history entry and totals are preserved by `a214d1c`. `test/recorder_test.rb:318-336` (`test_new_start_while_busy_discards_stale_live_without_history`) encodes the old overwrite contract (`live.id == ID_B`) and must change.

**D. Bounded pool size and eviction semantics?**
One constant `IN_FLIGHT_LIMIT = 64` inside `Recorder` (no new config option asked for). Each in-flight hash has ~14 keys with bounded strings (`string_value(id, 256)`, `opt_string` caps in `recorder.rb:215,229-230`) ≈ 1–2 KB ⇒ ≤ ~128 KB worst case. Compare `history_limit: 500`, `snapshot_limit: 12`, `max_subscribers: 8` (`recorder.rb:39`, `test/recorder_test.rb:338-395`); router `@queued` is an unsynchronized unbounded display counter (`lib/citri/router.rb:380,418`). When the pool is full, evict the oldest entry that is **not** the current `live` (warn once); do **not** fabricate an `engine_lost`/usage entry for evicted queued requests, since no `:finish` was observed. On `close`, flush every remaining pool entry through the existing `handle_engine_lost` semantics (zero usage, `EngineLost`, `recorder.rb:331-353`) so history/totals keep every treated request.

**E. Smallest complete change?**
Replace `@active` + `@superseded` in `lib/citri/dashboard/recorder.rb` with one bounded `@queue` (arrival order) plus a `@live_id` pointer (last `:progress` id): `handle_start` appends (evicting oldest non-live if over cap), `handle_progress` looks up by id in `@queue` (no id-mismatch drop) and sets `@live_id`, `handle_finish` computes the existing entry verbatim from `:272-324` and deletes it from `@queue` (clearing `@live_id` if it matched), `handle_engine_lost`/`close` flush all `@queue` entries, `snapshot` picks `@queue.find { |e| e[:id] == @live_id } || @queue.first` for `build_live`. **No change** to `frontend/src/lib/LiveView.svelte` (`:24-26` `queuedExtra`, `:30` `live = snapshot.live`, `:34` `newest = snapshot.requests[0]`, WIP card `:198-227`), to `lib/citri/router.rb`, to `/metrics` JSON schema (`LIVE_KEYS` in `test/test_helper.rb:15-16`), or to upstream citri-core.

## Eliminated

- hypothesis: History/totals loss is the current bug (`a214d1c` already fixed it).
  evidence: Read-only repro E1 ends with `requests_kept=2`, `history=["cmpl-bbb","cmpl-aaa"]`; `test/recorder_test.rb:845-899` pass on that contract.
  timestamp: 2026-12-30T18:26:06+01:00
- hypothesis: Frontend mapping swap or `queuedExtra` miscalculation causes the wrong WIP card.
  evidence: `frontend/src/lib/LiveView.svelte:30` consumes `snapshot.live` verbatim; `recorder.rb:173,195` supplies the wrong `active`. `router.rb:380,418` and `LiveView.svelte:24-26` only drive the lemon-drop count.
  timestamp: 2026-12-30T18:26:06+01:00
- hypothesis: One engine on citri-core 0.1.4 emits overlapping `:start` events.
  evidence: `SLOT.synchronize` wraps `:start`/`:finish` at `30c9da6:lib/citri/open_ai.rb#L239-L274`; mutually exclusive by `Mutex`. Overlap requires >=0.2.0 (or FakeEngine).
  timestamp: 2026-12-30T18:26:06+01:00

## Evidence

- timestamp: 2026-12-30T18:26:06+01:00
  checked: Read-only FakeEngine repro in Docker `ruby:3.3` (`-v /root/workspace/citri-project/citri-dashboard:/src:ro -I/src/lib`, `Recorder.new(FakeEngine, config_dir: false, rss_kb: -> { 1 })`): `start A(100,10)`, `progress A(50/100)`, `start B(200,20)`, `progress A(80/100)`, `finish A(stop, usage 100/5, timings 10/50)`, `progress B(100/200)`, `finish B(stop, usage 200/7, timings 20/50)`.
  found: stderr `citri-server: superseding active request cmpl-aaa (awaiting its :finish)`; right after `start B`, `live={:id=>"cmpl-bbb", :state=>"prefill", :prompt_processed=>0, :prompt_total=>200, :prompt_tokens=>200}`; `progress A(80/100)` leaves `live` unchanged at B/0; final `kept=2 history=["cmpl-bbb","cmpl-aaa"] live=idle`.
  implication: Exact PO symptom reproduced at event level; `a214d1c` fixed history/totals only, `live` and A's progress remain overwritten.
- timestamp: 2026-12-30T18:26:06+01:00
  checked: `kazuho/citri` tags v0.1.4 (`30c9da6`), v0.2.0 (`05e7467`), v0.2.1 (`2cb10c3`) and main 0.2.4 (`3d90255`) via Context7 source; local `/root/workspace/citri-project/citri-core/lib/citri/open_ai.rb:239-274` and `.scratch/citri-up/lib/citri/open_ai.rb:302-336` (`VERSION='0.2.1'`).
  found: `:start` moved from inside `SLOT.synchronize` (`30c9da6#L239-L242`) to before `running.synchronize { complete(...) }` (`05e7467#L305-L318`, `2cb10c3#L305-L318`, `3d90255#L319-L332`); Semaphore FIFO tickets at `lib/citri/semaphore.rb:14-22`; `:finish` in `ensure` (`3d90255#L348`), `:progress` only from inside `complete` (`3d90255#L321-L330`, `L49-L93`).
  implication: On gem >=0.2.0, `:start` = arrival/queued (not slot acquisition); queued arrivals legitimately precede the previous `:finish`, and last-`:progress` is the true processing signal.
- timestamp: 2026-12-30T18:26:06+01:00
  checked: `git status`, `git show a214d1c`, `lib/citri/dashboard/recorder.rb` (722 lines), `frontend/src/lib/LiveView.svelte` (244 lines), grep `@active|@superseded`.
  found: HEAD `a214d1c`; `@active`/`@superseded` appear only in `recorder.rb:77-78,125-127,173,216-221,235,265-268,325,331,352` (plus comments in `frontend/test/wip-queue-clarity.test.js:9` and `wip-queue-drops.test.js:9`); observer registered once at `recorder.rb:85`; `record` serializes under `@lock` and broadcasts `@cv` (`:149-163`).
  implication: Change is confined to `Recorder`; no other producer/consumer of `@active` exists.

## Resolution

root_cause: `Recorder` holds a single `@active` request (`recorder.rb:77`) and overwrites it on every `:start` (`handle_start`, `:211-232`), moving the previous request into `@superseded` for history only. `snapshot` (`:173,195`) builds `live` from `@active`, and `handle_progress` (`:239`) discards any `:progress` whose id != `@active[:id]`. With citri-core >=0.2.0, `:start` fires at arrival before `running.synchronize` (`kazuho/citri` `3d90255:lib/citri/open_ai.rb#L319` vs `#L332`), so a queued arrival hides the slot-holding request. `a214d1c` fixed only `@history`/`@totals` via `@superseded`.
fix: NOT APPLIED (diagnose-only). Recommended: bounded `@queue` + `@live_id` (last `:progress`, FIFO fallback) inside `recorder.rb`, preserving existing `build_live`, `handle_finish` entry construction and `handle_engine_lost` semantics; update `test/recorder_test.rb` contracts and add RED→GREEN tests.
verification: Read-only FakeEngine repro above; full suite not run (no code changed; baseline at `a214d1c` = 501 runs / 2971 assertions / 0 failures per `.planning/debug/autoupdate-workflow-eval.md:132`).
files_changed: [] (only `.planning/debug/wip-card-last-request-overwrites.md` written)

## Recommended fix scope & command routing (PM decision)

- **≤3 files (2 production/test + optional changelog)**: `lib/citri/dashboard/recorder.rb`, `test/recorder_test.rb`; optionally `CHANGELOG.md` under `## Unreleased` if PR convention requires. Zero frontend files, zero router files, zero new dependencies, unchanged `/metrics` JSON schema.
- **Routing table guidance**: single-file backend state fix + unit tests, no schema/platform/architecture change ⇒ fits `gsd-fast` or `gsd-quick` hotfix; a full phase is only warranted if the PO simultaneously wants engine-side `queued` upstream (`.planning/upstream-queue-issue.md`) or a WIP queue display redesign. **Final command choice belongs to the PM/PO after this report (not decided here).**

## Test plan (RED → GREEN)

Existing tests to change in `test/recorder_test.rb`:
1. `:318-336` `test_new_start_while_busy_discards_stale_live_without_history` — currently asserts the buggy overwrite (`live.id == ID_B` after `start B`). Rewrite to assert `live.id == ID_A`, `state`/`prompt_processed` from A's progress (50/100), `requests_kept == 0`; rename to `test_new_start_while_busy_keeps_processing_request_as_live`.
2. `:845-882` `test_superseded_start_keeps_both_requests_when_finishes_arrive` — keep all history/totals assertions; add step assertions: after `start B`, `live.id == ID_A` (A emitted `:progress`); after `finish A`, `live.id == ID_B`; after `finish B`, `live.state == 'idle'`.
3. `:884-899` `test_close_flushes_superseded_start_without_finish` — keep as-is (2 `engine_lost` entries `[ID_B, ID_A]`); optionally assert `live.state == 'idle'` after `close`.

New RED→GREEN tests in `test/recorder_test.rb`:
1. `test_queued_start_does_not_replace_live_processing_request`: `start A`, `progress A(50/100)`, `start B`, `progress A(80/100)` → `live.id == ID_A`, `prompt_processed == 80`; `finish A` → `live.id == ID_B`; `finish B` → `idle`, history `[ID_B, ID_A]`.
2. `test_progress_of_queued_request_updates_its_own_pool_entry`: `start A`, `start B`, `progress A` → live A; `finish B` first (queued disconnect) → B in history with real usage, live still A; `finish A` → `idle`.
3. `test_in_flight_pool_is_bounded`: emit `IN_FLIGHT_LIMIT + 40` `:start` events → live stays the progressing/first entry, pool size ≤ cap (bounded memory); `close` flushes only bounded entries without fabrication.
4. `test_close_flushes_all_in_flight_requests`: `start A`, `progress A`, `start B`, `start C`, `close` → 3 zero-usage `engine_lost` entries, `finish_counts == {'engine_lost' => 3}`, `live.state == 'idle'`.

Verification: Docker `ruby:3.3 rake test` (baseline 501 runs / 2971 assertions / 0 failures); `frontend` `npm test` unchanged (no frontend diff); no visual capture needed.

## Ponytail scope notes

Fix `Recorder`'s single `@active` → bounded pool + last-`:progress` pointer in `recorder.rb` only; skipped frontend, router, upstream `queued` issue and new config knobs. Risk: FIFO `:start` order can still differ from slot acquisition order on citri >=0.2.0, so `live` before the first `:progress` is a documented best-effort approximation.
