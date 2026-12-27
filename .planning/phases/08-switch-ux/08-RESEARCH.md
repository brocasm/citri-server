# Phase 8 — Research: switch backend state, journal, polling

Research only (no production code). Branch `feat/default-engine-switch-ux`;
phase 7 is already in the working tree (4-key `/control/settings`,
`requestJson`, Settings default-engine select are present). Sources read:
`08-CONTEXT.md`, `BRAINSTORM-phases-7-8-2026-12-26.md`, `07-REVIEW.md`,
`lib/citri/router/supervisor.rb`, `lib/citri/router.rb`,
`lib/citri/dashboard/server.rb`, `frontend/src/lib/derive.js`,
`frontend/src/lib/controls.js`, `frontend/src/lib/controls.svelte.js`,
`frontend/src/lib/ControlsView.svelte`, `frontend/src/app.css`,
`frontend/package.json`, and the pinned tests (`router_supervisor_test.rb`,
`router_test.rb`, `server_test.rb`, `controls.test.js`, `page-controls.test.js`).

## 0. Flags up front (CONTEXT vs current code)

These are the places where the locked CONTEXT assumes behaviour the code does
not have today; the planner must account for each.

1. **`restart` holds `@mutex` during the backoff sleep** —
   `supervisor.rb:117-122` synchronizes `{ entry[:state] = 'restarting'; ...
   @sleep.call(backoff) }`. `status`/`statuses` also take `@mutex`
   (`:131`, `:136`), so a poll during the backoff blocks instead of reading
   `restarting`. Writing `restarting` "before the backoff" is not observable
   unless the sleep is moved **outside** the mutex (write state/journal/phase_since
   under the lock, release, sleep, re-acquire to spawn). CONTEXT Q8.3/Q8.2
   implies this but does not call out the blocking mutex.
2. **CONTEXT Q8.5 claim "la garde tue le child à 300 s et le backend aboutit à
   `failed`/`engine_exited`" is not what current code does.**
   `Daemon#guarded_call` (`server.rb:403-412`) runs `ActionGuard.call(@guard,
   pid_box)` around `@runner.call_guarded(method, *args, pid_box:)` and on
   timeout calls `kill_child(pid_box[0])`. But `SupervisorRunner#call_guarded`
   (`server.rb:925-927`) ignores `pid_box` (`public_send(method, *args)`), so
   `pid_box[0]` stays `nil`; `kill_child(nil)` returns immediately.
   `ActionGuard` then kills the **Ruby worker thread** (`server.rb:457`), not
   the child process. A 300 s timeout during `start` leaves the child alive and
   the entry stuck at whatever fine phase was being executed (most likely
   `waiting_ready`, possibly `starting`), never `failed`/`engine_exited`.
   The 504 `timeout` reply still reaches the dashboard. This does not require a
   poll change, but it contradicts the CONTEXT's "souvent `waiting_ready` ou
   `failed`" expectation and means `isTransient` can stay true until the child
   dies / server restarts. Planner must decide whether to only document this,
   or whether the phase-8 supervisor work must make the timeout path reach
   `failed` (do not silently assume it already does).
3. **`restart` does not transition through `stopping` today.** It calls
   `terminate(backend)` while the entry stays in its previous state
   (`supervisor.rb:116`), then sets `restarting`. The CONTEXT stop/restart
   sequence (`stopping` → `terminating` → `exited` → `restarting`) requires an
   explicit `stopping` write before `terminate` in `restart`, plus journal
   reset at the start of an accepted restart.
4. **`maybe_restart` does not set `restarting` today.** It increments attempts
   under mutex, sleeps outside the mutex, then re-checks `state == 'failed'`
   and sets `starting` (`supervisor.rb:314-330`). The CONTEXT wants
   `restarting` (detail `auto attempt N`) written before its backoff sleep, and
   the journal continued (no reset).
5. **`restart`/`maybe_restart` are not guarded by `BUSY_STATES`.** `restart`
   has no state guard at all (`supervisor.rb:104-124`); only `start` has the
   busy guard today (`:67`, currently `%w[starting ready restarting]`). The new
   `BUSY_STATES` (including `stopping`, `waiting_ready`) must be applied where
   CONTEXT says (start guard, switch/running predicates, mounted,
   publisher_reachable, completions, reaper). Whether an accepted `restart`
   while `stopping` should be refused is not stated in CONTEXT — plan decision
   to flag, not invent silently.
6. **`Supervisor#start` busy guard currently lacks `stopping` and
   `waiting_ready`** (`supervisor.rb:67`). CONTEXT Q8.1 explicitly adds both
   via `BUSY_STATES`; this is a real change, not just a rename.
7. **`reaper` `next` does not skip `maybe_restart`.** In
   `start_reaper` (`supervisor.rb:296-305`) the `next` inside the mutex block
   returns from the block, then `maybe_restart(backend)` still runs. Today a
   death during `stopping` therefore skips the `failed` write (state not in the
   list) but still enters `maybe_restart`; its later `entry[:state] == 'failed'`
   check usually prevents a spawn. With `waiting_ready` added to the running
   list, the reaper must handle the death case cleanly; don't assume an
   early-`next` reaper exit without restructuring the guard.
8. **`enrich_status` currently only merges existing entries** (`router.rb:246-259`)
   and never adds supervisor-only backends (e.g. `mock`). Q8.1's "add missing
   supervisor keys sorted by name" is new code.
9. **`enrich_status` early-returns if `entries` is not an Array**
   (`router.rb:244`). Existing test
   `test_control_status_without_supervisor_table_is_unchanged`
   (`router_test.rb:371-381`) expects the exact payload when `statuses`
   raises. Keep that path byte-identical.
10. **DaisyUI is not a dependency** (`frontend/package.json`: bits-ui,
    tailwind, svelte, vite, adapter-static only). The repo uses custom
    `frontend/src/app.css` tokens/classes. "DaisyUI/native styling only"
    resolves to native elements + existing app.css classes + at most
    `.progress-panel` / `.log-tail`; no DaisyUI import, no new dependency.
11. **07-REVIEW minor finding 1 (stale settings after failed re-read).**
    `setSetting` chains `.then(() => loadSettings())` (`controls.js:196-210`)
    and `loadSettings()` swallows its own failure (`:168-192`), so a
    successful PUT + failed re-read leaves `settings`/select stale with only
    `settingsError = 'settings unavailable'`; nothing reconciles until reload
    or another successful PUT. CONTEXT phase 8 explicitly lists
    `loadSettings`/`setSetting` as non-goals ("settings inchangé"), so phase 8
    should **not** absorb the retry fix; note it as a follow-up (one retry in
    `setSetting` or a `saved; refresh to confirm` message). Same for 07-REVIEW
    nit 2 (dead `!response` / `typeof response.json` guards in
    `requestJson`) — phase 8 reuses `requestJson` as-is; optional cleanup only.
12. **`action()` and `refresh()` mechanics.** `refresh()` returns `undefined`,
    not a Promise (`controls.js:37-75`), so "await the confirmation refresh"
    needs a structural change. Also an **aborted/superseded** refresh still
    runs its `finally` and arms a new timer (`controls.js:66-74` only checks
    `inFlight === controller` for clearing `inFlight`, not for arming the
    timer). If `action()` triggers an immediate `refresh()` while a poll is in
    flight, the aborted poll can arm a timer and the new refresh arms another,
    overwriting `pollTimer` and leaking a zombie timer. Phase 8's
    "cancel + rearm / no zombie timer" must fix this guard (only the current
    controller arms the next poll, and/or cancel any pending `pollTimer`
    before arming).
13. **`progressBackend` fallback uses the local `selected` state**
    (`ControlsView.svelte:6`, default `'qwen4'`, only `qwen4`/`muse` options).
    As locked in Q8.7, `backends.find(b => b.backend === selected)` can show
    qwen4's stale journal even when muse is active or qwen4 never ran; this is
    the CONTEXT's chosen precedence (transient first, then selected, then
    active). Flag only; implement as locked unless PO reopens.
14. **Existing supervisor test helper `wait_starting` waits for
    `state == 'starting'`** (`router_supervisor_test.rb:86-95`), while the new
    start path moves to `waiting_ready` before blocking in the prober gate
    (`test_concurrent_start_while_starting_is_busy`, `:210-221`). That test
    will need to accept `waiting_ready` (or the helper must look at the new
    interim state). Also the deterministic `Clock` advances on every `call`;
    adding `phase_since` clock calls consumes ticks and can shift deadline
    tests (`deadline: 1`); verify existing timeout/backoff tests after adding
    transitions.
15. **`switch`/`start` interaction unchanged but affected by fine state.**
    `switch` selects running entries via `%w[starting ready restarting]`
    (`supervisor.rb:94`); add `waiting_ready`. `start` returns `busy` if the
    entry is in `BUSY_STATES`; note `start` on an already `ready` engine
    returns `busy` today; keep that semantics unless the plan says otherwise.
16. **`started_at` on restart failure.** Existing entry keeps its old
    `started_at` through a restart that never reaches `ready`
    (`entry` is not recreated in `restart`; only stamped at `ready`,
    `supervisor.rb:216`). `phase_since` is separate and reset at each
    transition; don't reuse `started_at` for phase duration (CONTEXT Q8.2).

## 1. Backend code today

### 1.1 `lib/citri/router/supervisor.rb`

- Constructor (`:33-57`): injected `catalog:, spawn:, kill:, reap:, log_io:,
  sleep:, clock:, prober: nil, reserve: nil, watch: true`. `@engines = {}`,
  `@mutex`, `@reaper_threads`, `@shutdown_done`. Production wiring passes
  `clock: -> { Time.now.to_i }` (`server.rb:824`).
- Entry shape created in `start` (`:73-75`): `{ ru:, models:, pid: nil,
  port: nil, state: 'starting', attempts: 0, log: +'', requests: 0,
  started_at: nil }`. No `phase_since`, no `journal` today. `:state` is the
  only state field; no `stopping`/`waiting_ready` ever written.
- `start` (`:61-79`): `entry = @catalog[backend]`, invalid_backend unless
  found; under mutex, busy if `current && %w[starting ready restarting].include?
  (current[:state])`; otherwise replaces `@engines[backend]` with a new entry and
  returns failure on busy; then `spawn_with_retry(backend, deadline)`.
  Because a new entry is created in `start`, journal reset for start is natural.
- `stop` (`:82-90`): invalid_backend if no entry; `return {ok:true, code:nil}
  if entry[:state] == 'stopped'` (idempotent no-op, must touch nothing per
  CONTEXT); otherwise `terminate(backend)` then mutex set `stopped`, returns
  ok. No `stopping` write → the root cause of invisible stop delay.
- `switch` (`:93-101`): running = entries with state in
  `%w[starting ready restarting]`; `stop(name)` for each running != backend;
  then `start(backend)`.
- `restart` (`:104-124`): invalid_backend if no entry; refuses
  `restart_limit` when `attempts >= MAX_ATTEMPTS` (`3`), refuses
  `restart_refused` when `log_tail.match?(FORBIDDEN_RESTART_RE)`; then
  `terminate(backend)`; then mutex: `state = 'restarting'`, `attempts += 1`,
  `backoff = BACKOFF[attempts-1] || BACKOFF.last`, **`@sleep.call(backoff)`
  inside the mutex**; then `spawn_with_retry(backend, deadline)`. Refusals
  touch nothing (satisfies Q8.3 "refus ne touche ni journal ni état ni
  phase_since").
- `status` (`:127-132`) / `statuses` (`:135-137`): `@mutex.synchronize {
  entry.dup }` / `transform_values(&:dup)` — shallow copy. Journal must be
  replaced (new array) not mutated; snapshot then stays stable.
- `count_request` (`:142-147`): increments `entry[:requests]` under mutex.
- `mounted` (`:150-152`): `@engines.find { |_name, entry| entry[:state] ==
  'ready' }` (no mutex). `publisher_reachable?` in router checks
  `mounted[1][:state] == 'ready'`.
- `autoup!` (`:158-170`): sequential `start(name)` per name, unknown names
  warn/skip, failures warn and continue. `start` blocks until ready; journal
  for each backend works normally.
- `spawn_with_retry` (`:197-253`): local `attempts = 0` (per-call counter,
  separate from `entry[:attempts]` retry-policy counter); `port =
  @reserve.call`; `pid = spawn_child`; mutex sets `pid`/`port`;
  `start_reaper` if `@watch`; `wait_ready(backend, port, deadline)`; on ok
  mutex sets `state = 'ready'`, `code = nil`, `started_at = @clock.call`; on
  not-ok: `terminate(backend)`, mutex sets `state = 'failed'`, `code`,
  `log_tail`, `pid = nil`, returns result with `pid` and `log_tail`; rescue
  `Errno::EADDRINUSE`: `kill_spawned`, retry until `attempts >= MAX_ATTEMPTS`
  then mutex `state='failed', code='port_exhausted', pid=nil`; rescue
  `StandardError`: mutex `state='failed', code='spawn_failed', pid=nil`.
  The `starting` → `waiting_ready` transition belongs before `wait_ready`
  (after spawn, when pid/port known), and `spawning` step per spawn attempt.
- `wait_ready` (`:272-281`): `started = @clock.call`; loop: return
  `{ok:false, code:'engine_exited', log_tail: log_tail(backend)}` if
  `child_dead?(backend)`; return ok if `@prober.call(port)`; return
  `{ok:false, code:'timeout', error:...}` if `@clock.call - started >= deadline`;
  else `@sleep.call(POLL_SECONDS)` (`0.5`). Death wins over port.
- `child_dead?` (`:283-288`): false unless `entry[:pid]`; `@reap.call(pid) == true`.
- `start_reaper` (`:292-310`): one thread per child; blocks on `@reap.call(pid)`;
  under mutex: `next unless entry && entry[:pid] == pid`; `next unless
  %w[starting ready restarting].include?(entry[:state])`; sets `failed`,
  `code='engine_exited'`, `log_tail`; after the block always calls
  `maybe_restart(backend)` (see flag 7).
- `maybe_restart` (`:314-330`): returns unless entry; returns if attempts >=
  MAX_ATTEMPTS or forbidden log tail; mutex increments attempts and computes
  backoff; `@sleep.call(backoff)` (outside mutex); re-reads entry; returns
  unless entry && `entry[:state] == 'failed'`; mutex sets `state='starting'`;
  `spawn_with_retry(backend, 600)` (hardcoded 600).
- `terminate` (`:352-375`): `pid = entry[:pid]`; return unless pid;
  `kill_child` (TERM); loop until `child_dead?` or elapsed >= `TERM_DEADLINE`
  (90); at `TERM_GRACE` (15) send KILL once; `@sleep.call(0.5)`; after loop
  `reap_thread(backend)&.join(2)`. This is where `terminating` (if pid) and
  `exited` (end, after join) steps belong.
- `shutdown!` (`:173-190`) TERM every live pid, joins each reaper 2 s;
  unaffected by phase work (but new `stopping` state must not break it).
- `log_tail` (`:395-406`): reads last `LOG_TAIL_BYTES` (2048) from injected
  `log_io`; `request` never stored in entry until failure (`entry[:log_tail]`).
- Constants: `MAX_ATTEMPTS = 3`, `BACKOFF = [2, 5, 10]`, `LOG_TAIL_BYTES =
  2048`, `FORBIDDEN_RESTART_RE = /model not found|draft not found/i`,
  `TERM_GRACE = 15`, `TERM_DEADLINE = 90`, `POLL_SECONDS = 0.5`.

### 1.2 `lib/citri/dashboard/server.rb`

- `BACKENDS = { 'qwen4' => 'citri-qwen4.service', 'muse' =>
  'citri-muse.service' }` (`:27`); `ACTIONS`, `MUTATING`, `CONFIRM_REQUIRED`,
  `CODES` (`:28-47`), `ACTION_TIMEOUT = 300` (`:35`), `UPDATE_TIMEOUT =
  3860` (`:42`). `status_reply`/`BACKENDS` stay unchanged per CONTEXT.
- `Daemon#handle` (`:156-198`): action allowlist `ACTIONS`; token check;
  non-status non-update actions require `BACKENDS.key?(backend)` (`:172`) →
  `invalid_backend` for `mock`; status → `status_reply`; mutating requires
  `@mutex.try_lock` (`busy`); `run_mutating_action` maps `start/restart` →
  `start_or_restart`, `stop` → `simple_action`, `switch` → `switch_action`.
- `status_reply` (`:244-253`): builds `backends` from `BACKENDS.map`:
  `{ 'backend' => name, 'unit' => unit, 'state' => runner_state(unit),
  'active' => state == 'active' }`; returns `{ 'ok' => true, 'action' =>
  'status', 'busy' => @mutex.locked?, 'backends' => backends, 'recent' =>
  recent_entries }`. `runner_state` calls `@runner.is_active(unit)` and
  rescues to `'unknown'`.
- `SupervisorRunner` (`:897-953`): `is_active(unit)` →
  `state_of(@supervisor.status(backend_of(unit)))`; `apply(action, unit)` →
  `@supervisor.public_send(action, backend)`; returns `[nil, '', status_ok]`
  on `{ok:true}` else `["code=#{code || 'unknown'}", '', status_fail]`;
  `reset_failed` no-op; `call_guarded(method, *args, pid_box: nil)` →
  `public_send(method, *args)` (ignores `pid_box`, flag 2); private
  `state_of(entry)` (`:931-940`): `return 'inactive' unless entry`; `ready` →
  `active`; `starting, restarting` → `activating`; `failed` → `failed`; else
  `inactive`. **Only real mapping change for phase 8: `waiting_ready` →
  `activating`** (`stopping`/`stopped` already fall to `inactive`; optionally
  list them explicitly). `backend_of(unit)` = `BACKENDS.key(unit) || unit`.
- `Daemon#guarded_call` (`:403-413`): `pid_box = [nil]`; `ActionGuard.call(
  @guard, pid_box) { @runner.call_guarded(method, *args, pid_box: pid_box) }`;
  `ActionGuard::TimedOut` → `kill_child(pid_box[0])` then raises
  `TimeoutError`. `ActionGuard` (`:431-460`): worker thread, join loop with
  deadline (monotonic), `worker.kill`, raise `TimedOut`.
- `start_or_restart` (`:325-357`): if `runner_state(unit) == 'failed'`, calls
  `@runner.reset_failed(unit)` then `guarded_call(:apply, action, unit)`;
  `simple_action` shown in `:330-357` shape: reads runner status/out/err,
  classifies `code = ok ? nil : runner_code(out) || "#{action}_failed"`,
  audits, returns `{ 'ok' => ok, 'action' => action, 'backend' => backend,
  'unit' => unit, 'exit_status' => exit_status, 'duration_ms' => duration,
  'code' => code, 'error' => ... }`; `TimeoutError` → audit `timeout` +
  `error_reply(req, 'timeout', unit: unit)`; `StandardError` → audit
  `spawn_failed` + error reply.
- `switch_action` (`:359-398`): stops each other allowlisted unit whose
  `runner_state(other) == 'active'` in BACKENDS order (returns `stop_failed`
  if a stop fails); if target already `active` returns `ok:true` with no
  start; else `guarded_call(:apply, 'start', unit)` and maps code.
- `Bridge` (`:959-1012`): unix-socket JSON exchange; `call` builds
  `{action, token, backend?, confirm?}`; `exchange` read deadline
  `@action_timeout` (default `ACTION_TIMEOUT`, but `build_router` passes
  `UPDATE_TIMEOUT + 60 = 3920` at `:865` — so the HTTP request can wait for
  the daemon's own 300 s ActionGuard timeout; the 504 arrives as a normal
  response). `reply.nil?` → `{ok:false, code: timed_out ? 'timeout' :
  'unknown_error'}`. `server_reply` maps `ok` → 200; `invalid_*` → 400;
  `busy` → 409; `timeout` → 504; else 502, and adds `'error' => code` to the
  JSON body.
- `build_router` (`:858-890`): `catalog = Catalog.discover(Config.config_dir(conf))`;
  `default_engine` from first non-empty `CITRI_AUTOUP_BACKENDS`; `persist` lambda
  (phase 7) writes only keys present (`:878-880`); `proxy`, `bridge` unless
  `handler`, `session`, `Router::Server.new(catalog:, supervisor:, dashboard:,
  server_handler:, session:, allowed_host:, busy_strict:, auto_switch:,
  default_engine:, settings_persist:)`. `serve` passes the raw supervisor
  (`runner.supervisor`) to `build_router` (`:650`), and `SupervisorRunner`
  wraps it for the daemon.
- `production_supervisor` (`:~790-825`): injected spawn/kill/reap/log_io/
  sleep, `clock: -> { Time.now.to_i }` (`:824`), catalog discovered again.
- `Router::Server#call` routes `/control/status`/`/control/action`/
  `/control/settings` to `server_route` (`router.rb:82-83`), so in production
  `status` goes through `Bridge` → daemon `status_reply` → `enrich_status` ←
  `@supervisor.statuses` (raw supervisor, same process).

### 1.3 `lib/citri/router.rb` — `enrich_status` (`:240-274`)

- `supervisor_table` (`:267-274`): nil unless `@supervisor.respond_to?(:statuses)`;
  `table = @supervisor.statuses`; returns table only if Hash; rescues → nil.
- `enrich_status(reply)` (`:240-265`):
  - `return reply unless reply.is_a?(Hash) && table`
  - `entries = reply['backends'] || reply[:backends]`
  - `return reply unless entries.is_a?(Array)`
  - maps entries: skip non-Hash; `name = entry['backend'] || entry[:backend]`;
    `info = table[name]`; skip when no info; merge `'ip' => '127.0.0.1'`,
    `'port' => info[:port]`, `'requests' => info[:requests]`, `'uptime' =>
    info[:started_at] ? (Time.now.to_i - info[:started_at]) : nil`.
  - returns `reply.merge('backends' => merged)` when reply has string key, else
    `reply.merge(backends: merged)`.
- Phase 8 additions: for existing entries with `info`, also add `phase`,
  `phase_since`, `phase_elapsed`, `journal`, `log_tail`; **append** supervisor
  keys absent from `entries` (sorted by name) with `backend`, `unit: nil`,
  derived `state`, `active: phase == 'ready'`, `ip: '127.0.0.1'`, `port`,
  `requests`, `uptime`, `phase`, `phase_since`, `phase_elapsed`, `journal`,
  `log_tail`.
- `phase_elapsed`: `now = Time.now.to_i` computed once (same instant as
  `uptime`), `phase_since` numeric → `[now - phase_since, 0].max`, else nil.
- `log_tail`: include only when `phase == 'failed'` and entry carries
  `:log_tail`; otherwise nil/absent. Never read the log file here.
- Derived `state` for added entries uses the same mapping as
  `SupervisorRunner#state_of` (`ready` → active; `starting`/`waiting_ready`/
  `restarting` → activating; `failed` → failed; `stopping`/`stopped`/absent →
  inactive). `publisher_reachable?` (`:279-284`) stays based on
  `@supervisor.mounted` and `state == 'ready'`.
- `settings_route` (`:153-224`) and `settings_payload` (`:228-231`) are phase 7
  code; untouched by phase 8. `server_route` (`:113-147`) merges `'queued'`
  and `'publisher_reachable'` after `enrich_status` (`:126-129`) — no change.
- `completions` (`:323-367`): `mounted = @supervisor.mounted`; busy_strict
  checks `entry[:state] == 'ready'`; if target ready serves; auto_switch calls
  `@supervisor.switch(backend)`; fallback forwards to mounted entry. With
  `mounted` = ready only, a stopping backend yields 503 `model_not_loaded` as
  CONTEXT describes; no code change needed beyond supervisor predicates.

## 2. Frontend code today

### 2.1 `frontend/src/lib/derive.js`

- `EM_DASH = '—'` (`:5`), `timeLabel(epochSeconds)` (`:109-114`, local
  HH:MM:SS, non-numeric → EM_DASH), `fmtUptime(seconds)` (`:117-126`: `<60` →
  `Ns`; `<3600` → `Nm Ns`; `<86400` → `Nh Nm`; else `Nd Nh`; non-finite or
  negative → EM_DASH).
- `ENGINE_STATE_VARIANT` (`:33-36`) frozen 5 keys: `running:'success'`,
  `stopped:'secondary'`, `starting:'warning'`, `stopping:'warning'`,
  `unknown:'danger'`. Phase 8 adds `restarting:'warning'` (6 keys).
- `engineState` (`:43-55`) today, exact order: empty/non-array → unknown; any
  `b.state === 'failed'` → unknown; `busy && pendingKind === 'start'` →
  starting; `busy && (stop|switch)` → stopping; `active = first b with
  active===true or state==='active'`; if `active && active.state ===
  'activating'` → starting; if `active && publisherReachable` → running; if
  `active` → starting; if any `state === 'activating'` → starting; else
  stopped. Phase 8 precedence Q8.4 inserts rules 5-7 before the active checks
  and drops the old `active.state === 'activating'` special case (covered by
  rule 7).
- `PHASE_LABELS` (`:76-78`) = `prefill/thinking/writing/tool_call` and
  `phaseLabel` (`:188-190`) — **names already taken** by the live WIP card;
  B1 corrected names: `ENGINE_PHASE_LABELS` / `enginePhaseLabel`. Keep
  `PHASE_LABELS`/`phaseLabel` untouched (`phaseBadge`, `decodeInfo` use them).
- New exports required by CONTEXT: `ENGINE_PHASE_LABELS` (7 phases: stopped,
  stopping, starting, waiting_ready, restarting, ready, failed → English
  labels), `enginePhaseLabel(phase)` (fallback EM_DASH), `stepLabel(step)`
  (10 steps, fallback EM_DASH; keep a frozen `ENGINE_STEP_LABELS` map if
  preferred), `isTransientPhase(phase)` and `isTransient(backends)` (phase, or
  state fallback, in `TRANSIENT_PHASES = stopping, starting, waiting_ready,
  restarting`). `isTransient` must tolerate null/non-array → false.
- `currentBackend({backends, engine})` (`:64-74`): first
  active (`active===true || state==='active'`) with non-empty backend; else
  snapshot model hints (`MODEL_BACKEND_HINTS` qwen4/muse); else null. Unchanged.

### 2.2 `frontend/src/lib/controls.js`

- `createControlsCore(options)` (`:5-240`): options `statusUrl='/control/status'`,
  `actionUrl='/control/action'`, `settingsUrl='/control/settings'`,
  `pollMs=5000`, `fetchImpl`, `now=Date.now`, `setTimer`, `clearTimer`,
  `onChange`. No `fastPollMs` yet.
- State vars (`:18-29`): `data`, `error`, `busy`, `pendingKind`, `updatedAt`,
  `daemonDown`, `settings`, `settingsError`, `updateMessage`, `pollTimer`,
  `inFlight`, `stopped`. `emit()` (`:31-33`) sends all fields (CONTEXT: no new
  state fields). `state` getter (`:236-238`) same fields.
- `refresh()` (`:37-75`): abort current `inFlight`; new AbortController;
  fetch `statusUrl` `{cache:'no-store', signal}`; `!response || !response.ok`
  throws `status non-2xx`; success (unless stopped/superseded by another
  controller) sets `data=value`, `error=null`, `daemonDown=false`,
  `updatedAt=now()`, emit; catch sets `error='control status unavailable'`,
  `daemonDown=true`, emit; finally: `if (inFlight === controller) inFlight =
  null; if (!stopped) pollTimer = setTimer(() => { pollTimer=null;
  refresh(); }, pollMs)`. No Promise returned; timer armed with fixed
  `pollMs`; aborted/old refresh still arms a timer (flag 12).
  Phase 8: `nextPollMs()` = `(busy || isTransient(data?.backends)) ?
  fastPollMs : pollMs` (`fastPollMs=1000` option); success handler must
  release `busy/pendingKind` when a held action sees a stable state; timer
  must be recalculated/cancelled+rearmed when busy toggles or state flips
  transient↔stable; `refresh()` needs to expose completion to `action()`.
- `action(kind, backend)` (`:78-103`): if `busy` return resolved; set
  `busy=true`, `pendingKind=kind`, emit; POST `actionUrl`, JSON, `cache:
  'no-store'`, headers content-type JSON, body `{action: kind, backend,
  confirm: true}`; `.then(() => null)` **ignores response status**; catch sets
  `error = \`action ${kind} failed\``, emit; finally `busy=false`,
  `pendingKind=null`, emit, `refresh()`. Phase 8: reuse `requestJson`; error
  `action ${kind} failed: ${code}` if code else `action ${kind} failed`;
  2xx leaves `error` untouched; hold `busy` through confirmation refresh and
  release only on stable state or failure/daemonDown; schema of POST body
  unchanged; one POST per action; action while busy ignored.
- `requestJson(url, init)` (`:151-166`, phase 7): `await fetchImpl`; if
  `!response || !response.ok`: try `response.json()`, if body object and
  `typeof body.code === 'string'` set `code`; throw `Error('request failed')`
  with `.code = code`; else `return response.json()`. Used today only by
  `setSetting`. Reuse in `action()`; no second helper. Dead guards at `:153`
  and `:156` are 07-REVIEW nit 2 (leave or simplify at plan's discretion).
- `loadSettings()` (`:168-192`): sets `stopped=false`; GET settings; maps to
  `{busy_strict, auto_switch, default_engine, catalog}`; `settingsError=null`;
  catch `settingsError='settings unavailable'`; never touches `daemonDown`.
  Unchanged.
- `setSetting(name, value)` (`:196-210`): PUT via `requestJson`, then
  `loadSettings()`; catch formats `settings ${name} failed: ${code}` /
  `settings ${name} failed`. Unchanged; see flag 11.
- `update()` (`:110-141`): POST `{action:'update', confirm:true}`; message
  from `response.ok`; catch restarting message; finally releases `busy`/
  `pendingKind`, emits, `refresh()`. Unchanged by CONTEXT (inherits fast poll
  while busy).
- `start()` (`:212-216`): `if (pollTimer || inFlight) return; stopped=false;
  refresh()`. `stop()` (`:218-226`): `stopped=true`; clear pollTimer/abort
  inFlight. Timer lifecycle must keep `start`/`stop` semantics (no new poll
  after stop; no double timer).
- Tests use injectable fake clock: `setTimer` returns id; `advance(ms)` fires;
  `clearTimer(id)` deletes; existing tests assert `clock.advance(5000)` triggers
  next poll and `stop()` stops all timers (`controls.test.js:137-162`). New
  fast/slow cadence tests must advance 1000/5000 accordingly.

### 2.3 `frontend/src/lib/controls.svelte.js`

- Rune wrapper around `createControlsCore`; `onChange` copies
  `data/error/busy/pendingKind/updatedAt/daemonDown/settings/settingsError/
  updateMessage` into `$state` (`:17-27`); forwards `start/stop/refresh/action/
  update/loadSettings/setSetting` (`:58-64`). CONTEXT: unchanged. No
  `$state` at module scope (static test).

### 2.4 `frontend/src/lib/ControlsView.svelte`

- Imports (`:3`): `ENGINE_STATE_VARIANT, engineState, currentBackend,
  timeLabel, fmtUptime, EM_DASH` from `#lib/derive.js`; `Switch` from
  `bits-ui`. Phase 8 adds `enginePhaseLabel`, `stepLabel`,
  `isTransientPhase` (and `isTransient` per CONTEXT file list;
  `progressBackend` expression uses `isTransientPhase(b.phase)`).
- Derived (`:9-23`): `data = controls.data`, `backends = data && Array.isArray(
  data.backends) ? data.backends : []`, `busy`, `daemonDown = controls.daemonDown
  || !data`, `state = engineState({ backends, busy, pendingKind:
  controls.pendingKind, publisherReachable: data ? data.publisher_reachable ===
  true : false })`, `variant = ENGINE_STATE_VARIANT[state] || 'secondary'`,
  `backendName = currentBackend({ backends, engine })`, `recent`,
  `errorText = controls.error`.
- Local state: `selected = $state('qwen4')` (`:6`), `confirmKind = $state(null)`;
  `unitFor(name)` maps muse/qwen4 service string (unchanged); enablement
  (`:30-33`): `startEnabled = !busy && !daemonDown && (stopped||unknown)`,
  `stopEnabled/restartEnabled = !busy && !daemonDown && running`,
  `selectEnabled = !busy && !daemonDown && (running||stopped||unknown)`.
- `lastActionLine` (`:35-42`) formats `recent[0]`: action/backend/time/code;
  `dismissError()` calls `controls.refresh()` (`:44-46`); confirm flow
  (`:48-70`); `onSelect` changes `selected`, opens confirm `switch` when
  `state === 'running'` (`:72-78`).
- Settings derived (`:83-90`): `settings`, `settingsErrorText`, `busyStrictOn`,
  `autoSwitchOn`, `settingsEnabled = !daemonDown`, `catalog`, `defaultEngine =
  settings?.default_engine ?? ''`, `defaultEngineMissing`; `$effect` loads
  settings on mount (`:92-94`); handlers (`:96-108`). Phase 7 already added
  the default-engine select (`:201-217`), hint (`:218`), bottom line (`:222`).
- Markup `/<section class="card" aria-label="Engine control" aria-busy={busy}>`/
  (`:113`):
  - daemon-down banner `{#if daemonDown && !busy}` (`:116-122`),
  - state banner (`:124-138`) with `<span class={`badge ${variant} big-badge`}>
    {state}</span>`, backend detail, Engine unit select `#controls-backend-select`
    (options `qwen4`, `muse`, `selected={selected === ...}`), hint `<p
    class="side-line" id="controls-backend-hint">` (`:139`),
  - `{#if errorText}` `.err-banner role="alert"` with Dismiss (`:141-147`),
  - `Backend details` table (`:149-168`): columns Backend/IP/Port/Requests/
    Uptime/State; rows `{#each backends as b (b.backend)}`; state cell
    `<span class={`badge ${b.active ? 'success' : 'secondary'}`}>{b.state}</span>`
    (raw daemon state, unchanged by phase 8); empty row text,
  - action buttons Start/Stop/Restart (`:170-174`) + hint (`:175`),
  - Settings section (`:177-223`),
  - inline confirm `role="alertdialog"` (`:225-243`),
  - Recent control actions table (`:245-262`) using `timeLabel(Date.parse(
    row.ts)/1000)` etc.
- Phase 8 insertion point per Q8.7: inside the existing `Engine control` card,
  between the state/hint (after `:139`) and the `Backend details` table (or
  after the table; plan decides). No new view/card, no new component.
- Page static tests (`page-controls.test.js`) read the source and regex-pin:
  `#controls-backend-select` options exactly `['qwen4','muse']` (`:27-35`),
  no `on:click`/`<slot>`, `#controls-backend-select` scoping (phase 7 fixed),
  enablement derivations include `!daemonDown` (`:79-89`), Settings select,
  hint and bottom-line strings, ghost option, `settingsEnabled = $derived(
  !daemonDown)` no busy (`:140-151`), backend table columns/labels
  (`:169-180`). New panel assertions must not break these (especially "exactly
  two options", "two Switch.Root", exact strings).

### 2.5 `frontend/src/app.css`

- Custom CSS with light/dark `--bg/--card/--fg/--muted/--border/--grid/--info/
  --success/--danger/--warning/--juice` tokens (`:5-23`); `.card` 2px radius,
  1px border, 2px top info rail (`:71-81`); `.badge` variants (`:105-115`);
  `.num` tabular-nums (`:61`); `.side-line` 11px muted (`:214`); `.err-banner`
  with danger left rail (`:266-271`); `.state-banner` (`:251-259`);
  `.inline-confirm` (`:261-265`); `.settings-section` with info left rail
  (`:273-277`); reduced-motion rule (`:290-298`). No `.progress-panel` or
  `.log-tail` yet. Add only those two selectors; reuse `.side-line`, `.badge`,
  `.num`, `.err-banner`, tokens. No DaisyUI dependency (see flag 10).

## 3. Pinned tests / harness notes

- `test/router_supervisor_test.rb`: deterministic `Clock` (step 1.0 per
  `call`), `FakeChild` with `alive`/`ignore_term`/`signals`, supervisor built
  with `watch: false`, prober succeeds on 2nd poll by default; `wait_starting`
  helper (`:86-95`) checks `state == 'starting'`; existing tests for
  start/stop/switch/restart/restart cap/refusal/shutdown/autoup
  (`:97-300`). `test_stop_sends_term_to_child_pid_and_marks_stopped` reads
  final state `stopped`; `test_switch_stops_active_before_starting_target`
  expects `ready`/`stopped`; `test_restart_caps_at_three_attempts_with_backoff`
  records `[2,5,10]` integer sleeps and attempts 3; `test_restart_refused...`
  checks no new spawn; `test_three_spawn_eaddrinuse_failures_give_port_exhausted`
  checks final `port_exhausted`; `test_live_child_that_never_accepts_times_out...`
  uses `deadline: 1` + fake clock. New tests need blocking fake
  kill/sleep/prober to observe `stopping`/`waiting_ready` before blocking
  (CONTEXT test points).
- `test/router_test.rb`: `FakeSupervisor` (`:17-41`) `status` dup, `mounted`
  first ready, `statuses` dup, `count_request`; `build_server` helper
  (`:142-149`) passes `**opts` minus fakes to `Router::Server.new`;
  `env_for` sets JSON content type; existing status tests `:319-381`
  (enrichment, publisher reachable, no-table exact payload); settings tests
  `:400+` (phase 7). New `enrich_status` tests should extend around `:319-381`
  and use fake entries with `:state`, `:port`, `:requests`, `:started_at`,
  `:phase_since`, `:journal`, `:log_tail`.
- `test/server_test.rb`: `ServerSupervisorRunnerTest` (`:1501-1550`) with
  `RecordingSupervisor` (status returns ready); `test_apply_maps_onto...`,
  `test_failure_carries...`, `test_is_active_translates_ready_to_active`.
  `ControlTestHelpers` + daemon tests around `:34` (fake runner `is_active`),
  `:548-557`, `:965-990` wiring; add `waiting_ready`/`stopping`/`restarting`
  cases here. Note `server_test.rb` `build_router` integration harness (phase 7)
  exists if needed.
- `frontend/test/controls.test.js`: `engineState` table `:13-44`; exact
  five-variant whitelist `:46-56` (becomes six); `currentBackend` `:60-86`;
  `fakeFetch` / `fakeClock` `:90-135`; polling test `:137-162` asserts advance
  5000 triggers poll and stop stops timers; `action` test `:164-190` expects
  exactly one POST, `busy` true during, `busy=false` after `await
  Promise.all([p1,p2])`, status re-read `>= 2`; 503/daemonDown test
  `:192-218`; abort/overlap test `:220-253` (asserts `checks[0].aborted`);
  settings tests `:256-532` (phase 7, leave green); update tests `:534-615`.
  New phase-8 tests: `restarting` precedence, `stopping` without busy,
  `waiting_ready`, `isTransient`, 1 s/5 s cadence with fakeClock, busy held
  then released on stable confirmation / error / daemonDown, action error
  codes, single POST, requestJson reuse.
- `frontend/test/page-controls.test.js`: static source checks listed in §2.4;
  add panel checks (`aria-label="Switch progress"`, `enginePhaseLabel`,
  `stepLabel`, `fmtUptime`, `{#each journal as e`, `log_tail`, `<pre
  class="log-tail">`, no `aria-live`, derive imports) without breaking existing
  assertions.

## 4. Planner-facing decisions still open (implementation-level only)

- Exact helper names/shape in Ruby (`transition(entry, state, step:, detail:)`,
  journal reset helper, phase derivation in `enrich_status`) — CONTEXT defers
  these; keep one mutex-guarded write helper so `state` and `phase_since` and
  journal are written together.
- `requestJson` error handling in `action`: 2xx body returned/ignored; non-2xx
  code string; network rejection has no code. Confirm `action()`'s promise
  resolves only after the confirmation refresh (needed by UI/handler and by
  existing test `await p1` timing).
- Timer rework in `controls.js`: make `refresh()` expose completion or attach
  the confirmation continuation; ensure only the current refresh arms the
  next timer; cancel pending timer before action-driven refresh and rearm at
  `nextPollMs()` on every busy/transient transition; keep `stop()` clearing
  all timers.
- `progressBackend`/panel position before or after the backend table (Q8.7
  leaves it to the plan); if after the table, page test selectors must match.
- Keep `07-CONTEXT` intact: `/control/settings` payload and `loadSettings` /
  `setSetting` untouched; `requestJson` shared; all phase 7 tests green.
