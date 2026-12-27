# Phase 8 — Switch backend : état `restarting`, journal et polling — PLAN

Base: `feat/default-engine-switch-ux` (citri-server / citri-dashboard). Phase 7
(4-key `/control/settings`, `requestJson`, default-engine select) is already in
the tree. Requirements: R-36, R-37, R-38, R-39.
Waves: Wave 1 backend (2 tasks), Wave 2 derive foundation (1 task), Wave 3
controls + view (2 tasks). Single-slot coding model: every task runs serially
in the order 08-01 → 08-02 → 08-03 → 08-04 → 08-05, one worktree per task
(worktrees named below), merged back to the base branch after each green run.

## Goal

Make switch / restart / stop of a backend continuously legible: expose the real
supervisor phase (`stopping`, `waiting_ready`, `restarting`, …), a timestamped
per-backend step journal, hold `busy` until the backend is back to a stable
state, poll at ~1 s during a transition (back to 5 s when stable), and show a
progress panel + `log_tail` on failure in the existing Engine control card. No
daemon protocol change, no new endpoint, no SSE.

Success criteria (from `08-CONTEXT.md`):

- `/control/status` carries per backend `phase`, `phase_since`,
  `phase_elapsed`, `journal` (≤ 20 `{ts, step, detail?}` entries), `log_tail`
  (only in phase `failed`), and also lists supervisor-table backends absent
  from `BACKENDS` (e.g. `mock`) with derived `state`/`active`.
- The supervisor writes the state and step **before blocking** (`stopping`
  before `terminate`, `starting` → `waiting_ready` before `wait_ready`,
  `restarting` before the backoff sleep).
- `controls.js#action()` reads the HTTP status via the phase-7 `requestJson`,
  surfaces the server `code`, holds `busy` until a stable state (or failure /
  server timeout), and polls at 1 s during a transient phase or an in-flight
  action, else 5 s.
- `derive.js` gains `restarting` (variant `warning`) in `ENGINE_STATE_VARIANT`
  (6 states) and the shared predicate `isTransient(backends)` used by
  `engineState` and the poll cadence.
- ControlsView shows a progress panel (backend, phase, elapsed, timestamped
  steps, `log_tail` on failure) inside the existing card.
- `07-CONTEXT` stays intact: `settings` untouched, `requestJson` shared without
  duplication, no phase-7 test broken.

## PO decisions (2026-12-27) — locked, do not reopen

- **PO-1 — WIRE THE KILL.** `SupervisorRunner#call_guarded` must register the
  child pid in the daemon's `pid_box` so `Daemon#guarded_call`'s `ActionGuard`
  TERM+KILLs the child on the 300 s `ACTION_TIMEOUT`. Today `SupervisorRunner#call_guarded`
  ignores `pid_box`, `pid_box` stays `[nil]`, the guard only kills the Ruby
  worker thread, and the child stays alive with the entry stuck in
  `waiting_ready`/`starting`.
- **PO-2 — MOVE THE RESTART BACKOFF SLEEP OUTSIDE `@mutex`.** Write
  `restarting` + `phase_since` (and the journal step) before sleeping, release
  the mutex, sleep, re-acquire to spawn — so `status`/`statuses` can read
  `restarting` during the 2/5/10 s backoff. (Today `supervisor.rb:117-122`
  sleeps inside `@mutex.synchronize`, so a poll blocks instead of observing
  `restarting`; same class of fix for `maybe_restart`'s state write, which
  already sleeps outside the mutex but never sets `restarting` today.)

Both decisions are part of the contract pinned by tests (see Task 08-01 and
08-02).

## Verified facts (do not re-search)

- `lib/citri/router/supervisor.rb`: `start` creates a fresh entry with
  `state: 'starting'` (guard `%w[starting ready restarting]`, l.67);
  `stop` sets `stopped` after `terminate` (l.82-90); `switch` selects
  `%w[starting ready restarting]` (l.94); `restart` sets `restarting` and
  sleeps inside `@mutex` (l.104-124); `status`/`statuses` do `entry.dup`
  (l.127-137); `mounted` = `entry[:state] == 'ready'` (l.150-152);
  `spawn_with_retry` (l.197-253); `wait_ready` (l.272-281); reaper
  `start_reaper` (l.292-310) `next`s inside the mutex block but still calls
  `maybe_restart` after the block; `maybe_restart` (l.314-330) increments
  attempts, sleeps outside mutex, re-checks `state == 'failed'`, sets
  `starting`; `terminate` (l.352-375).
- `lib/citri/dashboard/server.rb`: `Daemon#guarded_call` (l.403-413) passes
  `pid_box = [nil]` into `@runner.call_guarded(method, *args, pid_box:)`,
  `ActionGuard::TimedOut` → `kill_child(pid_box[0])`;
  `SupervisorRunner#call_guarded` (l.925-927) ignores `pid_box`;
  `SupervisorRunner#state_of` (l.931-940) maps `ready` → active,
  `starting`/`restarting` → activating, `failed` → failed, else inactive;
  `ACTION_TIMEOUT = 300`.
- `lib/citri/router.rb`: `enrich_status` (l.240-265) merges only existing
  entries, early-returns unless reply is a Hash, entries an Array and the
  supervisor table a Hash (`supervisor_table` l.267-274).
- `frontend/src/lib/controls.js`: `pollMs = 5000` (l.10); `refresh()` returns
  undefined, arms a fixed `pollMs` timer in `finally` even for an aborted
  refresh (l.66-74); `action()` ignores the response status and releases `busy`
  in `finally` (l.78-103); `requestJson` (l.151-166) already exists;
  `update()` (l.110-141) untouched; `loadSettings`/`setSetting` untouched.
- `frontend/src/lib/derive.js`: `ENGINE_STATE_VARIANT` 5 frozen keys (l.33-36),
  `engineState` (l.43-55), `PHASE_LABELS`/`phaseLabel` (l.76-78, l.188-190) are
  the live `prefill/thinking/writing/tool_call` vocabulary — never reuse those
  names; `EM_DASH`, `timeLabel`, `fmtUptime` exist.
- `frontend/src/lib/ControlsView.svelte`: card at l.113; state banner ends
  l.138; hint `<p class="side-line" id="controls-backend-hint">` l.139; error
  banner l.141-147; Backend details table l.149-168.
- `frontend/src/app.css`: `.inline-confirm` (l.261-264) and `.settings-section`
  (l.273-277) give the rail geometry to copy; tokens `--border`, `--card`,
  `--info`, `--bg`.
- `frontend/test/controls.test.js` pins `ENGINE_STATE_VARIANT` as exactly five
  keys (l.46-56); engineState tests l.13-44; `fakeFetch`/`fakeClock` l.91-135.
- `test/router_supervisor_test.rb` `Clock` advances 1.0 s per `call` (l.14-25),
  `wait_starting` waits for `state == 'starting'` (l.86-95), used at l.214.
- `test/server_test.rb` `ServerSupervisorRunnerTest` (l.1501-1550) with
  `RecordingSupervisor#status` returning `{ state: 'ready', port: 9911, models: [] }`.

## Decisions taken by this plan (CONTEXT deferred these)

1. **Supervisor helper shape (Ruby).** Private helpers, always called while
   holding `@mutex` (no internal lock):
   - `transition(entry, state, step: nil, detail: nil)` — one `@clock.call`
     value `ts`; sets `entry[:state] = state`, `entry[:phase_since] = ts`,
     appends the journal step with the same `ts` when `step` given; returns
     `ts`.
   - `note(entry, step, detail: nil, ts: @clock.call)` — journal append only
     (used by `terminate` for `terminating`/`exited`, and by `spawn_with_retry`
     for `spawning`).
   - `reset_journal(entry)` — `entry[:journal] = []`.
   - Journal entries are internal Ruby hashes with **symbol keys**
     `{ ts:, step: }` (+ `detail:` only when non-nil); JSON serialization gives
     the string keys required by Q8.3. `entry[:journal]` is always **replaced**
     (`(Array(entry[:journal]) + [item]).last(JOURNAL_MAX)`), never mutated in
     place, so `entry.dup` snapshots stay stable.
   - Constants: `JOURNAL_MAX = 20`,
     `BUSY_STATES = %w[starting waiting_ready ready restarting stopping].freeze`,
     `RUNNING_STATES = %w[starting waiting_ready ready restarting].freeze`.
   - `started_at` is set to the `ts` returned by the `ready` transition
     (`entry[:started_at] = transition(entry, 'ready', step: 'ready')`) — the
     uptime anchor stays ready-only and no extra clock tick is consumed.
2. **`start` guard** uses `BUSY_STATES` (adds `stopping` and `waiting_ready`).
   `switch`/reaper use `RUNNING_STATES`; `mounted`, `publisher_reachable?` and
   `completions` stay ready-only (unchanged). **No new guard on `restart`**
   beyond the existing `restart_limit`/`restart_refused` refusals (the daemon
   already serializes mutating actions with `@mutex.try_lock`); after the
   out-of-mutex backoff sleep, `restart` aborts with `{ok: false, code: 'busy'}`
   (no spawn, no journal write) if the entry's state is no longer `restarting`
   (e.g. a concurrent `stop` landed during the backoff). This closes the window
   opened by moving the sleep out of the mutex.
3. **Cleanup state before `terminate` in the `spawn_with_retry` failure path.**
   Before `terminate(backend)` on a not-ready/timeout failure, set
   `transition(entry, 'stopping')` (no journal step) so the reaper ignores the
   child's death during cleanup (death in `stopping` is not in
   `RUNNING_STATES`) and does not mark `engine_exited` / auto-restart on top of
   the real `timeout` failure. Then `terminate` (notes `terminating`/`exited`)
   and `transition(entry, 'failed', step: 'failed', detail: code)`.
4. **Reaper `next` bug fixed by block return value.** `start_reaper`'s mutex
   block computes a boolean `failed` (entry exists, `entry[:pid] == pid`,
   state in `RUNNING_STATES`, then sets `code`/`log_tail` and transitions
   `failed` + step `failed` detail `engine_exited`); `maybe_restart(backend)`
   is called only when that boolean is true.
5. **`maybe_restart` sets `restarting` before its sleep** (detail `auto attempt N`),
   keeps the journal (no reset), sleeps outside the mutex, then re-checks
   `entry[:state] == 'restarting'` (not `failed`) before transitioning
   `starting` (step `starting`) and spawning.
6. **Router `enrich_status`.** Whitelist
   `SUPERVISOR_PHASES = %w[stopped stopping starting waiting_ready restarting ready failed].freeze`;
   `phase` is the info's `:state` only when in that list, else `nil`.
   `phase_since` is the value only when Numeric, else `nil`. One
   `now = Time.now.to_i` per `enrich_status` feeds both `uptime` and
   `phase_elapsed` (`[now - phase_since, 0].max`). Every enriched entry gets
   all new keys (`phase`, `phase_since`, `phase_elapsed`, `journal`,
   `log_tail` — `log_tail` is `nil` unless `phase == 'failed'`, never a file
   read). `journal` is `info[:journal]` when it is an Array, else `[]`.
   Supervisor-only entries are appended at the end of the backend array sorted
   by name with `'unit' => nil`, derived daemon `state` (same 4-line mapping as
   `SupervisorRunner#state_of`), `'active' => phase == 'ready'`, `ip`
   `127.0.0.1`, `port`/`requests`/`uptime` and the same new fields. The early
   return for a non-Hash reply/entries or a missing/non-Hash table is
   byte-identical to today.
7. **Server `state_of`** adds `'waiting_ready'` to the `activating` branch
   (`stopping`/`stopped` keep falling through to `inactive`).
   **`call_guarded` pid registration**: when `pid_box` is given and
   `method == :apply`, resolve `backend = backend_of(args[1])` and start a
   watcher thread that every 0.05 s reads `@supervisor.status(backend)` and
   writes `pid_box[0] = entry[:pid]` when the pid is non-nil (rescue
   StandardError → loop ends), then `public_send(method, *args)`; `ensure`
   kills the watcher. Anchor a `ponytail:` comment: 50 ms poll on the entry, the
   pid is only read by the daemon on the 300 s guard timeout.
8. **Frontend labels/whitelists** (derive.js): `ENGINE_PHASE_LABELS` (7 keys),
   `ENGINE_STEP_LABELS` (10 keys), `enginePhaseLabel`, `stepLabel` with an
   own-property lookup helper (`Object.hasOwn(map, key) ? map[key] : EM_DASH`,
   non-string → `EM_DASH`) so `'constructor'`/`'toString'` from a malformed
   payload never leak; `TRANSIENT_PHASES` frozen array; `isTransientPhase`;
   `isTransient(backends)` uses `b.phase` when it is a non-empty string, else
   `b.state` (literal Q8.4 — daemon `activating` alone is NOT transient).
   `PHASE_LABELS`/`phaseLabel` untouched.
9. **controls.js mechanics**: internal `holding` flag (not in `state`); helper
   `clearPoll()`, `nextPollMs()`, `armPoll()`, `releaseAction()`; `refresh()`
   now returns a Promise and only the current (non-superseded) refresh clears
   `inFlight` and arms the next timer; `action()` awaits the confirmation
   refresh and applies a failure message **after** it (so the refresh's
   `error = null` cannot wipe `action ${kind} failed[: code]`).
10. **Panel placement & imports** (ControlsView): panel inserted immediately
    after the Engine unit hint (`l.139`) and before the error banner, inside the
    existing Engine control card; imports add `enginePhaseLabel`, `stepLabel`,
    `isTransientPhase` from `#lib/derive.js` (`isTransient` is used by
    controls.js only; the CONTEXT test note "import isTransient" is satisfied
    by the `isTransientPhase` import). CSS adds exactly two top-level selectors
    `.progress-panel` and `.log-tail`.
11. **Test placement**: new whitelist/predicate tests (`ENGINE_PHASE_LABELS`,
    `enginePhaseLabel`, `ENGINE_STEP_LABELS`, `stepLabel`, `TRANSIENT_PHASES`,
    `isTransientPhase`, `isTransient`) go in `frontend/test/derive.test.js`;
    `engineState`/variant/cadence/busy/action tests stay in
    `frontend/test/controls.test.js`; panel static checks in
    `frontend/test/page-controls.test.js`.

## Contract tables

### Phase vocabulary and journal steps (server)

States (`entry[:state]`, exposed as `phase`): `stopped | stopping | starting |
waiting_ready | restarting | ready | failed`. Steps (10, closed):
`stopping | terminating | exited | restarting | starting | spawning |
waiting_ready | ready | stopped | failed`.

| Operation | State transitions (one `transition` each) | Journal steps in order |
|---|---|---|
| `start` (new entry) | (entry created) `starting` → `waiting_ready` → `ready` (or `failed`) | `starting`, `spawning` (per spawn attempt), `waiting_ready`, `ready` / on failure `terminating` (if pid), `exited`, `failed`(`detail: code`) |
| `stop` (not stopped) | reset journal → `stopping` → `stopped` | `stopping`, `terminating` (if pid), `exited` (if pid), `stopped` |
| `stop` (already stopped) | none | none (state, journal, `phase_since` untouched) |
| `restart` accepted | reset journal → `stopping` → `restarting` (`detail: "attempt N"`) → backoff (outside `@mutex`) → `starting` → `waiting_ready` → `ready`/`failed` | `stopping`, `terminating`, `exited`, `restarting`, `starting`, `spawning`, `waiting_ready`, `ready` |
| `restart` refused (`restart_limit`/`restart_refused`) | none | none |
| `switch` | `stop` on each running non-target (own reset/journal), `start` on target | per above |
| reaper death (state ∈ `RUNNING_STATES`) | `failed` (`detail: engine_exited`) → `maybe_restart`: `restarting` (`detail: "auto attempt N"`) → sleep → `starting` → … | journal continued (no reset): `failed`, `restarting`, `starting`, `spawning`, `waiting_ready`, `ready`/… |
| reaper death while `stopping` / `stopped` / `failed` | none (`maybe_restart` not called) | none |
| `terminate` (pid present) | no state change | `terminating` at start, `exited` after the join |

Journal entry: `{ ts: <@clock int>, step: <string>, detail?: <string> }`,
`detail` always a server-fixed code/number (`attempt N`, `auto attempt N`,
`engine_exited`, `timeout`, `port_exhausted`, `spawn_failed`).

---

## Wave 1 — Backend (2 tasks, disjoint files; serial on the single slot: 08-01 then 08-02)

### Task 08-01 — Supervisor fine phases, `phase_since`, step journal

- **Worktree:** `08-supervisor` (branch from `feat/default-engine-switch-ux`).
- **Files:** `lib/citri/router/supervisor.rb`,
  `test/router_supervisor_test.rb`.
- **TDD RED:** write the tests below first; run
  `ruby -Ilib -Itest test/router_supervisor_test.rb` in Docker ruby:3.3 and
  confirm failures (no `stopping`/`waiting_ready`, `journal` nil,
  `phase_since` nil, `restart` blocks `status` during backoff, `start` not busy
  while `stopping`). Commit `test(08-01): pin supervisor fine phases and step journal`.
- **GREEN implementation** in `supervisor.rb`:
  - Add `JOURNAL_MAX`, `BUSY_STATES`, `RUNNING_STATES` and the private helpers
    `transition`, `note`, `reset_journal` (plan decision 1; all under `@mutex`
    by the caller).
  - `start`: guard on `BUSY_STATES`; fresh entry gains `phase_since: nil`,
    `journal: []`; call `transition(fresh, 'starting', step: 'starting')`
    inside the same mutex block before returning from it.
  - `stop`: check `entry[:state] == 'stopped'` and return `{ok: true, code: nil}`
    under `@mutex` without writing; else `reset_journal`, `transition(entry,
    'stopping', step: 'stopping')`, then `terminate(backend)`, then
    `transition(entry, 'stopped', step: 'stopped')`.
  - `switch`: select running entries with `RUNNING_STATES`.
  - `restart`: refusals unchanged and before any write; then under mutex
    `reset_journal` + `transition(entry, 'stopping', step: 'stopping')`;
    `terminate(backend)`; under mutex `entry[:attempts] += 1`,
    `transition(entry, 'restarting', step: 'restarting', detail: "attempt #{attempt}")`,
    compute backoff; **sleep outside `@mutex`** (PO-2); re-check under mutex
    `entry[:state] == 'restarting'` else return
    `{ ok: false, code: 'busy', error: 'restart superseded' }`; then
    `spawn_with_retry(backend, deadline)`.
  - `spawn_with_retry`: in the mutex block after `spawn_child` set `pid`/`port`
    and `note(entry, 'spawning')`; then (if `@watch`) `start_reaper`; then
    `@mutex.synchronize { transition(entry, 'waiting_ready', step: 'waiting_ready') }`
    before `wait_ready`. On `result[:ok]`:
    `entry[:started_at] = transition(entry, 'ready', step: 'ready')` and
    `entry[:code] = nil`. On not-ok: `transition(entry, 'stopping')` (no step),
    `terminate`, then under mutex `entry[:code]`, optional `:log_tail`,
    `entry[:pid] = nil`, `transition(entry, 'failed', step: 'failed', detail: result[:code].to_s)`.
    `Errno::EADDRINUSE` exhaustion: under mutex set code `port_exhausted`, pid
    nil, `transition(entry, 'failed', step: 'failed', detail: 'port_exhausted')`.
    `StandardError` rescue: code `spawn_failed`, pid nil,
    `transition(entry, 'failed', step: 'failed', detail: 'spawn_failed')`.
    EADDRINUSE retry keeps the existing `retry` loop (no state change; state is
    still `starting`; the next successful spawn notes `spawning` again).
  - `terminate`: when `pid` present, `@mutex.synchronize { note(entry, 'terminating') }`
    before `kill_child`, and `@mutex.synchronize { note(entry, 'exited') }`
    after `reap_thread(backend)&.join(2)`.
  - `start_reaper`: block returns `failed` boolean as in plan decision 4;
    `maybe_restart(backend) if failed`.
  - `maybe_restart`: under mutex increment attempts, compute backoff,
    `transition(entry, 'restarting', step: 'restarting', detail: "auto attempt #{attempt}")`;
    sleep outside mutex; re-read entry, return unless
    `entry && entry[:state] == 'restarting'`; under mutex
    `transition(entry, 'starting', step: 'starting')`; `spawn_with_retry(backend, 600)`.
  - Keep `mounted`, `publisher_reachable?` inputs, `count_request`,
    `shutdown!`, `status`/`statuses`, `autoup!` unchanged.
- **Tests to add in `test/router_supervisor_test.rb`:**
  1. `start` blocking prober (prober blocks on a Queue until the test observed
     the state): while blocked, `status('qwen4')[:state] == 'waiting_ready'`
     and journal starts `starting`, `spawning`, `waiting_ready`; after release
     final state `ready` with trailing step `ready`; `phase_since` matches the
     injected `Clock` value at each transition; `started_at` is `nil` while
     blocked and equals the `ready` transition's `phase_since` after.
  2. `stop` with a child that ignores TERM (so `terminate` waits) and a sleep
     that blocks on a gate: run `stop` in a thread, while blocked assert
     `status['qwen4'][:state] == 'stopping'` (not `ready`), journal has
     `stopping` then `terminating`; release, join, final `stopped` with journal
     `[stopping, terminating, exited, stopped]`.
  3. `restart` accepted with a blocking sleep gate: run in a thread; while
     blocked, `status` **returns** (proves the mutex is released — PO-2) with
     state `restarting`, journal `stopping, terminating, exited, restarting`
     and `detail == "attempt 1"`; release → `status` eventually `ready`,
     attempts == 1, journal continues `starting, spawning, waiting_ready,
     ready`.
  4. `restart` refusals (`restart_limit` with attempts 3; `restart_refused`
     with a forbidden log tail): snapshot `status` before and after → state,
     journal, `phase_since` identical, no new spawn.
  5. `restart` superseded during backoff (a `stop` lands while the sleep gate
     is held): after release the call returns `{ok: false, code: 'busy'}` and
     no spawn happened (spawn list unchanged after the stop's own state).
  6. `phase_since` stamped from the injected `Clock` on every transition;
     `started_at` only set at `ready`.
  7. `stop` on an already `stopped` backend: second call returns ok and leaves
     state, journal and `phase_since` unchanged.
  8. Journal shape/order/cap: entries have `:ts` (Clock), `:step`, optional
     `:detail`; reset at the start of a new `stop`/`start`; cap at 20 —
     white-box: take the live entry after a `stop`
     (`@supervisor.instance_variable_get(:@engines)['qwen4']`), call
     `@supervisor.send(:note, entry, 'stopped')` 25 times, assert
     `entry[:journal].size == 20` and the oldest entries were dropped.
  9. Reaper (`watch: true` supervisor in this test): child dies while `ready`
     → state `failed`, journal step `failed` detail `engine_exited`, then
     `maybe_restart` runs: during the blocking sleep state is `restarting`
     (readable), journal continued (no reset) with `restarting` detail
     `"auto attempt 1"`; release → `starting` step, attempts 1.
  10. Reaper ignores a death while `stopping`: with `watch: true`, a `stop`
     whose child dies during TERM does not add a `failed` step and does not
     call `maybe_restart` (attempts unchanged, final state `stopped`).
  11. Existing tests adjusted only where the new vocabulary requires it:
     `wait_starting` helper (l.86-95) accepts `%w[starting waiting_ready]` so
     `test_concurrent_start_while_starting_is_busy` (l.214) still finds the
     blocked start; add a `start` while `stopping` → `busy` assertion. If a
     `Clock`-tick-sensitive test (deadline/backoff counts) shifts, adjust only
     that test's expectation; the recorded backoffs must still be `[2, 5, 10]`.
- **Verification:** targeted suite green, then
  `rake test` in the Docker ruby:3.3 container. Commit
  `feat(08-01): expose supervisor phases, phase_since and journal`.

### Task 08-02 — `/control/status` enrichment + daemon phase mapping + kill wiring

- **Worktree:** `08-exposure` (branch from the merged 08-01 result).
- **Files:** `lib/citri/router.rb`, `lib/citri/dashboard/server.rb`,
  `test/router_test.rb`, `test/server_test.rb`.
- **Depends on:** Task 08-01's phase/step vocabulary (contract above), not its
  code — no shared files.
- **TDD RED:** add the tests below; `ruby -Ilib -Itest test/router_test.rb` and
  `ruby -Ilib -Itest test/server_test.rb` fail (enrich lacks the keys /
  supervisor-only entry; `state_of('waiting_ready')` is `inactive`; `pid_box`
  stays nil). Commit
  `test(08-02): pin enriched status fields and pid-box kill wiring`.
- **GREEN implementation:**
  - `lib/citri/router.rb` (`enrich_status`): plan decision 6 — `SUPERVISOR_PHASES`,
    one `now`, `supervisor_fields(info, now)` helper producing `ip`/`port`/
    `requests`/`uptime`/`phase`/`phase_since`/`phase_elapsed`/`journal`/
    `log_tail`, `derived_state(state)` helper, append supervisor-only entries
    (sorted by name) after the existing entries keeping daemon `state`/`active`
    untouched for existing entries. Return `reply.merge('backends' => merged)`
    or symbol-key equivalent exactly as today. Do not touch `settings_route`,
    `settings_payload`, `server_route`, `publisher_reachable?`, `completions`.
  - `lib/citri/dashboard/server.rb`:
    - `SupervisorRunner#state_of`: `when 'starting', 'waiting_ready', 'restarting' then 'activating'`.
    - `SupervisorRunner#call_guarded`: pid watcher per plan decision 7
      (`pid_box && method == :apply`, `backend_of(args[1])`, 0.05 s poll of
      `@supervisor.status(backend)`, write non-nil `:pid`, rescue
      `StandardError`, `ensure watcher&.kill`) with the `ponytail:` comment.
      Do NOT touch `status_reply`, `BACKENDS`, `ACTIONS`, `ACTION_TIMEOUT`,
      `Daemon#guarded_call`, `Daemon#kill_child`, `ActionGuard`.
- **Tests to add:**
  - `test/router_test.rb` (extend around the existing status tests l.319-381,
    using the `FakeSupervisor` table):
    1. Existing backend entry with supervisor info (`state: 'ready'`,
       `phase_since`, `journal`) → payload entry keeps daemon `state`/`active`
       and adds `phase: 'ready'`, `phase_since`, `phase_elapsed` (equal to
       `now - phase_since`; compute expected with a before/after `Time.now.to_i`
       window), `journal` copied, `log_tail: nil`.
    2. Supervisor-only backend (`mock` ready) absent from `backends` → appended
       at the end, `unit: nil`, `state: 'active'`, `active: true`,
       `ip: '127.0.0.1'`, port/requests/uptime/phase/phase_since/phase_elapsed/
       journal present; two missing names sorted alphabetically.
    3. `log_tail` returned only when `phase == 'failed'` and the info carries
       `:log_tail`: failed with tail → echoed; ready with a residual `:log_tail`
       → `nil`; failed without `:log_tail` → `nil`.
    4. Fake info without `:state`/`:journal`/`:phase_since` → `phase: nil`,
       `journal: []`, `phase_elapsed: nil`, no crash; unknown `:state` string →
       `phase: nil`.
    5. Supervisor table non-Hash (`statuses` returns `[]`) and raising → payload
       unchanged (existing test stays green).
    6. `phase_since` non-numeric → `phase_since: nil`, `phase_elapsed: nil`.
  - `test/server_test.rb`:
    1. `SupervisorRunner#is_active`: `starting`, `waiting_ready`, `restarting`
       → `activating`; `ready` → `active`; `failed` → `failed`; `stopping`,
       `stopped`, absent entry → `inactive` (extend `RecordingSupervisor` to
       take a state).
    2. `call_guarded` registers the child pid: a supervisor whose `status`
       returns `{ state: 'starting', pid: 4242 }` and whose `start` blocks on a
       Queue → run `runner.call_guarded(:apply, 'start', 'citri-qwen4.service',
       pid_box: box)` in a thread, wait (≤ 2 s) until `box[0] == 4242`, release,
       thread finishes; watcher thread gone.
    3. Existing `ServerSupervisorRunnerTest` calls with
       `RecordingSupervisor#status` (no `:pid`) stay green.
    4. End-to-end timeout kill: a daemon-level test (or subclass overriding
       `kill_child`) with a tiny `@guard`, a fake runner whose `call_guarded`
       writes `pid_box[0] = 4242` and sleeps past the guard → the timeout path
       calls `kill_child(4242)` and the mapped reply is `timeout` (504 at the
       router mapping). Implementer picks the existing daemon test harness
       (`ControlTestHelpers`) — the assertion is that the recorded pid reaches
       `kill_child`.
- **Verification:** `ruby -Ilib -Itest test/router_test.rb`,
  `ruby -Ilib -Itest test/server_test.rb`, then full `rake test`.
  Commit `feat(08-02): enrich /control/status and wire child pid into the action guard`.

---

## Wave 2 — Frontend derive foundation (1 task; must precede 08-04 and 08-05)

### Task 08-03 — `derive.js`: 6th state, phase/step labels, transient predicate

- **Worktree:** `08-derive`.
- **Files:** `frontend/src/lib/derive.js`, `frontend/test/derive.test.js`.
- **TDD RED:** add the derive tests; `node --test test/derive.test.js` fails
  (missing exports / 5-key variant / old `engineState`). Commit
  `test(08-03): pin engine phase labels and transient predicate`.
- **GREEN implementation** in `derive.js` (plan decision 8):
  - `ENGINE_STATE_VARIANT`: add `restarting: 'warning'` (frozen 6 keys).
  - `TRANSIENT_PHASES = Object.freeze(['stopping', 'starting', 'waiting_ready', 'restarting'])`.
  - `isTransientPhase(phase)` → `TRANSIENT_PHASES.includes(phase)`.
  - `isTransient(backends)` → non-array/null → false; true when any entry's
    `phase` (when a non-empty string; else `state`) is transient.
  - `ENGINE_PHASE_LABELS` (7 frozen keys: `stopped: 'Stopped'`,
    `stopping: 'Stopping'`, `starting: 'Starting'`,
    `waiting_ready: 'Waiting for readiness'`, `restarting: 'Restarting'`,
    `ready: 'Ready'`, `failed: 'Failed'`), `ENGINE_STEP_LABELS` (10 frozen
    keys: `stopping: 'Stopping'`, `terminating: 'Terminating'`,
    `exited: 'Exited'`, `restarting: 'Restarting'`, `starting: 'Starting'`,
    `spawning: 'Spawning'`, `waiting_ready: 'Waiting for readiness'`,
    `ready: 'Ready'`, `stopped: 'Stopped'`, `failed: 'Failed'`).
  - `enginePhaseLabel(phase)`, `stepLabel(step)` using an own-property lookup
    helper (`Object.hasOwn`, non-string → `EM_DASH`).
  - Rewrite `engineState` with the exact Q8.4 precedence:
    1 empty/non-array → `unknown`; 2 any `state === 'failed' || phase === 'failed'` →
    `unknown`; 3 `busy && pendingKind === 'start'` → `starting`;
    4 `busy && (stop|switch)` → `stopping`; 5 any `phase === 'restarting'` →
    `restarting`; 6 any `phase === 'stopping'` → `stopping`; 7 any
    `phase === 'starting' || phase === 'waiting_ready' || state === 'activating'`
    → `starting`; 8 active (`active === true || state === 'active'`) &&
    `publisherReachable` → `running`; 9 active → `starting`; 10 else `stopped`.
    Keep the existing signature/options.
  - Leave `PHASE_LABELS`, `phaseLabel`, `currentBackend`, `timeLabel`,
    `fmtUptime`, `EM_DASH` and everything else untouched.
- **Tests to add in `frontend/test/derive.test.js`:**
  - `ENGINE_PHASE_LABELS` exactly 7 frozen keys, each exact label;
    `enginePhaseLabel` returns them, unknown/`undefined`/`'toString'`/number → `EM_DASH`.
  - `ENGINE_STEP_LABELS` exactly 10 frozen keys, each exact label; `stepLabel`
    same fallbacks.
  - `TRANSIENT_PHASES` exact 4 values; `isTransientPhase` true for the 4, false
    for `ready`/`stopped`/`failed`/`activating`/missing/number.
  - `isTransient`: null/non-array/[] → false; `[{phase:'waiting_ready'}]` →
    true; `[{state:'activating'}]` → false (no phase, `activating` not in the
    list); `[{phase:'ready', state:'activating'}]` → false (phase wins);
    `[{backend:'x'}]` → false; mixed list with one transient → true.
- **Verification:** `node --test test/derive.test.js` green (from `frontend/`).
  Commit `feat(08-03): add restarting state, phase labels and isTransient`.

---

## Wave 3 — Frontend controls + view (2 tasks, disjoint files; serial: 08-04 then 08-05)

### Task 08-04 — `controls.js`: fast cadence, busy held to stable, action error codes

- **Worktree:** `08-controls` (branch from merged 08-03 since it imports
  `isTransient` from `./derive.js`).
- **Files:** `frontend/src/lib/controls.js`, `frontend/test/controls.test.js`.
- **TDD RED:** add the controls tests; `node --test test/controls.test.js` fails
  (6-key variant, engineState precedence, no fast poll, busy released
  immediately, error without code). Commit
  `test(08-04): pin fast poll cadence and busy release`.
- **GREEN implementation** in `controls.js` (plan decision 9):
  - `import { isTransient } from './derive.js';`
  - Option `fastPollMs = 1000` (with the existing `pollMs = 5000`).
  - Internal `holding = false`; helpers `clearPoll()`, `nextPollMs()` =
    `(busy || isTransient(data?.backends)) ? fastPollMs : pollMs`,
    `armPoll()` (clears any pending timer, returns if `stopped`, arms
    `setTimer(() => { pollTimer = null; refresh(); }, nextPollMs())`),
    `releaseAction()` (`holding = false; busy = false; pendingKind = null;
    emit(); armPoll();`).
  - `refresh()` returns the promise chain. Only when `inFlight === controller`
    at `finally` does it clear `inFlight` and call `armPoll()` (if not
    stopped) — a superseded/aborted refresh never arms a timer. In the success
    branch, after storing `data`/clearing `error`/`daemonDown`, if
    `holding && !isTransient(data.backends)` release busy/pendingKind/holding
    before `emit()`. In the catch branch (current controller only), additionally
    release busy/pendingKind/holding unless `pendingKind === 'update'` (update
    owns its own release).
  - `action(kind, backend)`:
    1. `if (busy) return Promise.resolve();`
    2. `busy = true; pendingKind = kind; holding = false; emit(); clearPoll(); refresh();`
       (immediate status read; aborts any in-flight poll).
    3. POST via `requestJson(actionUrl, { method: 'POST', cache: 'no-store',
       headers: { 'content-type': 'application/json' }, body: JSON.stringify({
       action: kind, backend, confirm: true }) })` — the phase-7 helper reused
       as-is; a rejection stores `failure = err && err.code ?
       \`action ${kind} failed: ${err.code}\` : \`action ${kind} failed\``
       (no emit yet); 2xx leaves `error` untouched.
    4. `.then(() => refresh())` — await the confirmation refresh.
    5. After it resolves: if `failure` → `error = failure; releaseAction();`
       (the error is applied after the refresh cleared it); else if
       `isTransient(data?.backends)` → `holding = true` (busy stays, pendingKind
       stays `kind`, the 1 s poll continues; refresh releases on the first
       stable state) ; else `releaseAction()`.
  - `update()` unchanged; `loadSettings()`/`setSetting()` unchanged;
    `requestJson` unchanged (do not absorb 07-REVIEW nit 2); `state` shape
    unchanged (no new field); `start()`/`stop()` keep their semantics (`stop()`
    clears `pollTimer`, aborts `inFlight`, sets `stopped = true`; an aborted
    refresh's `finally` must not arm a timer).
- **Tests to add in `frontend/test/controls.test.js`** (keep the phase-7
  settings/update tests green; update the "exactly five states" test to six):
  - `ENGINE_STATE_VARIANT`: 6 frozen keys, `restarting === 'warning'`.
  - `engineState`: `phase:'restarting'` → `restarting` (beats
    `state:'activating'` and busy+start); `phase:'stopping'` without busy →
    `stopping`; `phase:'waiting_ready'` → `starting`; `state:'failed'` or
    `phase:'failed'` → `unknown`; `phase:'ready'` + active + reachable →
    `running`; `phase:'restarting'` beats a `phase:'stopping'` entry (order
    5 before 6); busy+switch still `stopping` even with a restarting entry
    (order 4 before 5); existing table preserved.
  - `isTransient`/`isTransientPhase` imported and spot-checked (import
    assertion: `controls.js` imports `isTransient` from `./derive.js`, not a
    local copy of the list).
  - Cadence with `fakeClock`: stable status (`{backends: []}` or phases
    `ready`/`stopped`) → next poll at 5000 ms (advance 1000 → no poll, advance
    4000 → poll); status with `{backends:[{backend:'qwen4', phase:'waiting_ready'}]}`
    → next poll at 1000 ms; `busy` → 1000 ms; after a transient→stable refresh
    the pending timer is re-armed at 5000 ms (advance 1000 → no poll).
  - Busy held: POST 2xx + confirmation status showing `phase:'waiting_ready'`
    → after `await p` `busy === true`, `pendingKind === 'switch'`; a later poll
    showing `phase:'ready'` (advance 1000) → `busy === false`,
    `pendingKind === null`; POST 2xx + stable confirmation → `busy === false`
    right after `await p`; POST non-2xx (504 `{code:'timeout'}`) → after
    `await p` `busy === false` and `error === 'action switch failed: timeout'`
    (survives the confirmation refresh); status refresh failing (`daemonDown`)
    while busy → busy released, `daemonDown === true`.
  - Error codes: 502 `{code:'engine_exited'}` → `action switch failed: engine_exited`;
    504 `timeout` → `action stop failed: timeout`; non-2xx without code /
    non-JSON body → `action stop failed`; network rejection → same format.
  - One POST per action; `action()` while busy ignored; no zombie timer after
    `stop()` and after an aborted/superseded refresh (pending timer count
    stable).
  - `requestJson` reuse: only one helper definition in the source (static
    regex count of `async function requestJson` === 1).
- **Verification:** `node --test test/controls.test.js test/derive.test.js`
  green. Commit
  `feat(08-04): hold busy until stable, 1s/5s poll, action error codes`.

### Task 08-05 — `ControlsView.svelte` progress panel, `.progress-panel`/`.log-tail` CSS, CHANGELOG

- **Worktree:** `08-view` (branch from merged 08-03; 08-04 shares no files).
- **Files:** `frontend/src/lib/ControlsView.svelte`, `frontend/src/app.css`,
  `frontend/test/page-controls.test.js`, `CHANGELOG.md`.
- **TDD RED:** add the static assertions; `node --test
  test/page-controls.test.js` fails (no panel, no selectors). Commit
  `test(08-05): pin switch progress panel in ControlsView`.
- **GREEN implementation:**
  - `ControlsView.svelte`:
    - Imports: add `enginePhaseLabel`, `stepLabel`, `isTransientPhase` to the
      `#lib/derive.js` import line.
    - Derivations (after `backendName`):
      ```js
      const progressBackend = $derived(
        backends.find((b) => b && isTransientPhase(b.phase)) ||
        backends.find((b) => b && b.backend === selected) ||
        backends.find((b) => b && b.backend === backendName) ||
        null
      );
      const journal = $derived(Array.isArray(progressBackend?.journal) ? progressBackend.journal : []);
      const logTail = $derived(typeof progressBackend?.log_tail === 'string' ? progressBackend.log_tail : '');
      ```
    - Markup inserted immediately after the hint paragraph
      `<p class="side-line" id="controls-backend-hint">…</p>` (l.139) and before
      the error banner, exactly per `08-UI-SPEC.md §3`:
      ```svelte
      {#if progressBackend && (journal.length > 0 || logTail !== '')}
        <section class="progress-panel" aria-label="Switch progress">
          <p class="progress-title">Switch progress — {progressBackend.backend}</p>
          <p class="side-line num">Phase: {enginePhaseLabel(progressBackend.phase)} · {fmtUptime(progressBackend.phase_elapsed)}</p>
          <ol class="progress-steps">
            {#each journal as e (e.ts + e.step)}
              <li class="num">
                {timeLabel(e.ts)} {stepLabel(e.step)}{e.detail ? ` — ${e.detail}` : ''}
              </li>
            {/each}
          </ol>
          {#if progressBackend.phase === 'failed' && logTail !== ''}
            <pre class="log-tail">{logTail}</pre>
          {/if}
        </section>
      {/if}
      ```
      No `aria-live`, no `role="status"`, no auto-scroll, no new component,
      no change to the Backend details table/columns/State cell, no change to
      `selected` options, no change to settings/confirm/recent sections, no
      `on:click`, no `<slot>`, no raw `b.phase`/`e.step` used as text or class
      outside the whitelisted helpers. `phase_elapsed` comes only from the
      server field (never a browser-clock tick).
  - `app.css`: add exactly two selectors inside the existing style block, next
    to `.settings-section`:
    ```css
    .progress-panel {
      margin-top: 12px; padding: 12px 14px; border: 1px solid var(--border);
      border-left: 4px solid var(--info); background: var(--card);
      border-radius: 2px; font-size: 12px;
    }
    .log-tail {
      margin: 10px 0 0; padding: 8px 10px; border: 1px solid var(--border);
      background: var(--bg); font-size: 11px; line-height: 1.4;
      overflow: auto; max-height: 12rem; white-space: pre-wrap;
      word-break: break-word;
    }
    ```
    No new palette token, no DaisyUI, no Tailwind utility substitution.
  - `CHANGELOG.md`: one `### Added`/`### Changed` Unreleased line: switch
    progress — fine supervisor phases (`stopping`/`waiting_ready`/`restarting`),
    `/control/status` step journal + `log_tail` on failure, 1 s/5 s adaptive
    polling with `busy` held until stable, and the Engine control progress panel.
- **Tests to add in `frontend/test/page-controls.test.js`** (keep all existing
  assertions green):
  - `aria-label="Switch progress"` present; `<section class="progress-panel"`;
    `{#each journal as e` present; `progressBackend.phase === 'failed'`;
    `<pre class="log-tail">{logTail}</pre>` present; no `aria-live` anywhere in
    `ControlsView.svelte`.
  - The `#lib/derive.js` import line contains `enginePhaseLabel`, `stepLabel`,
    `isTransientPhase`; `fmtUptime`/`timeLabel` still imported.
  - Hidden condition contains both `journal.length > 0` and `logTail !== ''`.
  - `progressBackend` derivation prefers `isTransientPhase` then `selected` then
    `backendName` then `null`.
  - Source check: no `${b.phase}` / `${e.step}` interpolation or raw phase/step
    as a class; phase/step labels go through the helpers.
  - `app.css` contains `.progress-panel` and `.log-tail`; the existing token
    block is unchanged (no new `--` custom properties outside it).
  - Existing: exactly two `#controls-backend-select` options `qwen4`/`muse`;
    two `Switch.Root`; exact settings hint/bottom-line strings;
    `settingsEnabled = $derived(!daemonDown)`; no `on:click`; no `<slot>`;
    `controls.svelte.js` no new state field / no module-scope `$state`.
- **Verification:** `node --test test/page-controls.test.js` green, then full
  frontend `npm test` and `npm run build` (Svelte compilation gate), then the
  full Ruby `rake test` as the phase gate. Commit
  `feat(08-05): add switch progress panel, log tail and styles`.

---

## Edge cases and failure modes

| Case | Behavior |
|---|---|
| Daemon down during a switch | `refresh()` fails → `daemonDown`, `busy`/`pendingKind`/`holding` released, panel keeps last data (or hidden if none); next timer 5 s (no 1 s zombie). |
| POST that never replies | `busy` stays true, buttons disabled, poll continues at 1 s; a fetch rejection sets `error` and releases `busy`. No client-side hard timeout. |
| 504 `timeout` from the 300 s guard | `error = "action <kind> failed: timeout"` (applied after the confirmation refresh), `busy` released; the panel continues from the real phase. With PO-1 the `ActionGuard` now TERM+KILLs the child via `pid_box[0]`; with the production reaper (`watch: true`) the child's death marks `failed`/`engine_exited` + step `failed` and then the existing auto-restart policy may show `restarting`/`starting`; the worker thread is killed (Ruby `ensure` releases `@mutex`), so the entry leaves `waiting_ready`. With `watch: false` (unit tests) no reaper runs and the entry stays in its fine phase. |
| Kill window before pid recorded | The watcher only sees a pid once `spawn_with_retry` stores it on the entry; a blocked `spawn_child` call that never returns a pid for 300 s would still leave `pid_box[0]` nil — accepted ceiling (a real spawn returns immediately). |
| POST ok but state still transient (auto-switch/reaper concurrent) | `busy` held (`holding = true`), polls at 1 s, released by the first successful refresh showing a stable state. |
| `stop` during a manual restart backoff | The restart aborts after the sleep with `{ok: false, code: 'busy'}` and does not spawn (no state/journal write by restart). |
| Reaper death during `stopping` | Not in `RUNNING_STATES` → ignored; no `failed` step, no `maybe_restart`. |
| Death during `waiting_ready`/`ready`/`starting`/`restarting` | Reaper marks `failed`/`engine_exited` + step, then `maybe_restart` (auto attempt) continues the journal. |
| `start` while `stopping`/`waiting_ready`/`starting`/`ready`/`restarting` | `busy` (new `BUSY_STATES`); no spawn on a child still releasing VRAM. |
| Supervisor-only backend (`mock`) started at boot | Present in `/control/status` via `enrich_status` (derived state, `active` = ready, phase/journal), shown in the table and panel; `/control/action` still refuses it with 400 `invalid_backend`. |
| Backend never started | No supervisor entry → existing daemon entry has no `phase`/`journal`; badge `stopped`/`unknown`, panel hidden. |
| Long `stopping` (TERM_GRACE 15 s → KILL, TERM_DEADLINE 90 s) | Phase `stopping` from the click; steps `stopping` → `terminating` → `exited` → `stopped` (or `restarting`); `mounted` nil → 503 `model_not_loaded` instead of forwarding to a dying engine. |
| Long `waiting_ready` (up to 600 s manual, 300 s guarded) | Phase `waiting_ready` + step, `phase_elapsed` advances on each 1 s poll (server-computed); failure → `failed` + step + `log_tail`. |
| Restart refused (`restart_limit`, `restart_refused`) | 502 with code in the err-banner; journal/state/`phase_since` unchanged. |
| Fake entry without `:state`/`:journal`/`:phase_since` | `phase: nil`, `journal: []`, `phase_elapsed: nil`, no crash. |
| Supervisor table absent/non-Hash | Payload unchanged (existing test). |
| Journal > 20 steps | Only the last 20 kept (ring buffer, in memory only). |
| Stable 5 s poll | `journal`/`log_tail` stay in the payload (Q8.8), so the panel does not flicker at 5 s; `log_tail` present while phase is `failed`. |
| Unknown phase/step string | Labels return `EM_DASH` (own-property lookup), never raw server text. |
| `phase_elapsed` absent/non-numeric | `fmtUptime` → `EM_DASH`; no browser-clock fabrication. |
| `selected` fallback shows another backend's last journal | Locked Q8.7 precedence (transient → selected → active); flagged in research, implemented as locked. |
| 07-REVIEW minor 1 / nit 2 | NOT absorbed: `setSetting` stale-after-failed-re-read and the dead guards in `requestJson` stay as-is; follow-up only. |

Security notes: no new endpoint, no auth/CSRF/body-limit change; `phase`
whitelisted server- and client-side, `step` rendered only through `stepLabel`,
`log_tail` only sent in `failed` and rendered escaped in `<pre>`, never read
from disk in `enrich_status`; `/control/action` allowlist unchanged.

## Files touched

- Wave 1: 08-01 `lib/citri/router/supervisor.rb`, `test/router_supervisor_test.rb`;
  08-02 `lib/citri/router.rb`, `lib/citri/dashboard/server.rb`,
  `test/router_test.rb`, `test/server_test.rb`.
- Wave 2: 08-03 `frontend/src/lib/derive.js`, `frontend/test/derive.test.js`.
- Wave 3: 08-04 `frontend/src/lib/controls.js`, `frontend/test/controls.test.js`;
  08-05 `frontend/src/lib/ControlsView.svelte`, `frontend/src/app.css`,
  `frontend/test/page-controls.test.js`, `CHANGELOG.md`.
- Planning: `.planning/phases/08-switch-ux/08-PLAN.md` (this plan).
- Untouched: `frontend/src/lib/controls.svelte.js`,
  `lib/citri/dashboard/config.rb`, `lib/citri/router/catalog.rb`,
  `/control/settings`, `status_reply`, `BACKENDS`, action allowlist, audit log,
  `loadSettings`/`setSetting`/`update()`, `requestJson` body, `PHASE_LABELS`.

## Ponytail scope notes (deliberate skips + upgrade path)

- **No SSE, no new endpoint, no separate journal fetch, no log persistence**:
  the journal rides the existing `/control/status` poll; in-memory ring buffer
  of 20 per backend. Add persistence/streaming only if the PO wants history
  across server restarts.
- **No log file reads / viewer / filter / action-history aggregate**: only the
  supervisor-held `log_tail` in `failed`; upgrade path is a log viewer phase.
- **No client-side clock ticking for duration and no hard client timeout**:
  `phase_elapsed` is server-computed on each poll, the POST verdict (or the
  300 s guard 504) is the bound. Add a tick only if sub-second duration matters.
- **No poll faster than 1 s, no extra poll while stable**: 5 s cadence is
  reused unchanged; `fastPollMs` is an option with a 1000 ms default.
- **No daemon protocol change** (`state` values, `status_reply`, `BACKENDS`,
  action allowlist untouched): the fine phase arrives through `phase`.
- **No new dependency, no DaisyUI, no new palette token, no new card/view/
  component**: native markup + existing classes + at most `.progress-panel`/
  `.log-tail`.
- **No retry-policy / backoff / timeout-constant refactor**: only the mutex
  placement and the `restarting` state write change; `MAX_ATTEMPTS`,
  `BACKOFF`, `TERM_GRACE`, `TERM_DEADLINE`, `ACTION_TIMEOUT`, `POLL_SECONDS`
  untouched.
- **pid watcher is a 50 ms poll thread inside `call_guarded`** (not a
  supervisor callback/observer): a `ponytail:` comment names the ceiling and
  the upgrade path (have `Supervisor` accept a pid observer) if the poll ever
  matters.
- **No settings/update/`requestJson` cleanup**: 07-REVIEW findings stay as
  follow-ups.
- **Tests extend existing suites only** (`router_supervisor_test.rb`,
  `router_test.rb`, `server_test.rb`, `derive.test.js`, `controls.test.js`,
  `page-controls.test.js`); no new suite, no DOM test framework (`npm run
  build` is the Svelte compile gate).

## Follow-ups (explicitly deferred, not part of phase 8)

- 07-REVIEW minor 1: `setSetting` can leave `settings` stale when the PUT
  succeeds and the re-read fails (one retry or a `saved; refresh to confirm`
  message).
- 07-REVIEW nit 2: dead `!response` / `typeof response.json` guards in
  `requestJson` (one-line simplification).
- 07-REVIEW nit 3: duplicated autoup parse line in `server.rb` (optional).
- Known pre-existing race (not fixed here): when the child dies naturally while
  `wait_ready` polls, the reaper and `wait_ready`'s failure path can both write
  `failed`/`failed` (duplicate journal step). Move the failure handling under
  one owner only if it shows in the field.

## Verification commands

Ruby (Docker `ruby:3.3`, project convention; no host Ruby):

```bash
# targeted (Wave 1)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && \
   ruby -Ilib -Itest test/router_supervisor_test.rb && \
   ruby -Ilib -Itest test/router_test.rb && \
   ruby -Ilib -Itest test/server_test.rb"

# full suite (final gate)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```
(`-Ilib -Itest` is required: `test_helper` is not on the load path otherwise,
see 07-REVIEW. If `test/dashboard_build_test.rb` needs a built dashboard, run
the frontend build first — unrelated prerequisite.)

Frontend (from `frontend/`):

```bash
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
# targeted
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache node --test \
  test/derive.test.js test/controls.test.js test/page-controls.test.js
```

Expected RED evidence before GREEN:
- 08-01: tests fail on `state == 'ready'` during stopped TERM, `journal` nil /
  missing steps, `restart` blocking `status` during the backoff, `start` not
  busy while `stopping`.
- 08-02: enriched entries lack `phase`/`journal`/`phase_elapsed`; `mock` absent
  from `backends`; `is_active('…waiting_ready…')` returns `inactive`; `pid_box`
  stays `[nil]` during a blocked `apply`.
- 08-03: missing named exports (`ENGINE_PHASE_LABELS`, `stepLabel`,
  `isTransient`, …), 5-key `ENGINE_STATE_VARIANT`, `restarting` not returned
  by `engineState`.
- 08-05: static assertions for the panel/CSS fail.

## Acceptance criteria

- [ ] PO-1: `SupervisorRunner#call_guarded` registers the child pid in
      `pid_box` for `:apply`; the 300 s `ActionGuard` timeout kills the child
      via `kill_child(pid_box[0])`; pinned by a `server_test.rb` test.
- [ ] PO-2: `restart` writes `restarting` + `phase_since` + journal step,
      sleeps outside `@mutex`, and `status` returns `restarting` while the
      backoff sleeps; `restart` aborts with `busy` if superseded during the
      sleep; pinned by tests.
- [ ] Supervisor entry carries `phase_since` and bounded journal (≤ 20,
      replaced never mutated, reset at the start of a new operation, continued
      by the reaper auto-restart); fine states written before blocking
      (`stopping` before `terminate`, `starting`/`waiting_ready` before
      `wait_ready`, `restarting` before the backoff); `BUSY_STATES`/`RUNNING_STATES`
      applied (start guard, switch, reaper); reaper ignores deaths in
      `stopping` and only calls `maybe_restart` when it marked the failure.
- [ ] `/control/status` carries `phase`, `phase_since`, `phase_elapsed`,
      `journal`, `log_tail` (failed-only) on every enriched entry and appends
      sorted supervisor-only backends with derived `state`/`active`; daemon
      `state`/`active` untouched; non-Hash table payload unchanged.
- [ ] `SupervisorRunner#state_of` maps `waiting_ready` to `activating`;
      `stopping`/`stopped` to `inactive`.
- [ ] `derive.js`: `ENGINE_STATE_VARIANT` exactly six frozen keys with
      `restarting: 'warning'`; `ENGINE_PHASE_LABELS`/`stepLabel`/`enginePhaseLabel`
      whitelists with `EM_DASH` fallbacks; `TRANSIENT_PHASES`/`isTransientPhase`/
      `isTransient`; `engineState` follows the exact 10-rule precedence.
- [ ] `controls.js`: `requestJson` reused by `action()` (single helper), error
      `action ${kind} failed[: code]` survives the confirmation refresh, `busy`
      held through a transient confirmation and released on the first stable
      refresh / failure / `daemonDown`; poll 1 s while `busy` or transient, 5 s
      stable; only the current refresh arms a timer (no zombie timer); `state`
      shape unchanged; `update`/`loadSettings`/`setSetting` unchanged.
- [ ] `ControlsView.svelte`: progress panel inside the Engine control card
      with exact copy/markup of `08-UI-SPEC.md §3`, hidden with no journal and
      no `log_tail`, no `aria-live`, labels via derive helpers, `log_tail`
      `<pre>` only in `failed`; `app.css` gains only `.progress-panel` and
      `.log-tail`; Backend details table unchanged.
- [ ] Tests red→green captured in `router_supervisor_test.rb`, `router_test.rb`,
      `server_test.rb`, `derive.test.js`, `controls.test.js`,
      `page-controls.test.js`; Ruby Docker `rake test`, frontend `npm test`
      and `npm run build` all pass.
- [ ] One-line `CHANGELOG.md` entry; no production file outside the listed
      files; no new dependency/endpoint/palette token; no commit made by the
      planner.
