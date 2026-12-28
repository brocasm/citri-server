# Phase 9 — Update : journal de progression + log_tail — PLAN

Base: `feat/update-log-tail` (citri-server / citri-dashboard, branched from
`origin/dev`; phases 7 and 8 are in the tree). Requirements: R-40, R-41, R-42,
R-43. Waves: Wave 1 backend (2 tasks), Wave 2 derive (1 task), Wave 3 controls +
view (2 tasks), Wave 4 artifacts (security → review → verification).
Single-slot coding model (`omniroute/combo-coding-local`): tasks run serially in
order 09-01 → 09-02 → 09-03 → 09-04 → 09-05, one worktree per task (named
below), merged back to the base branch after each green run. 09-03/09-04 have no
dependency on Wave 1 code (contract only) and may be executed before the backend
tasks if the slot is reprioritized.

## Goal

Make the manual update continuously legible, mirroring the phase-8 switch:
expose per-gem progression (`fetching`, `verifying`, `installing`, `ready`,
`failed`) through a timestamped journal in `/control/status`, keep `busy` while
the update is not terminal, and show a progress panel + `log_tail` (failure
only) inside the existing `.update-card` of `InfoView`. No HTTP contract change:
the POST `update` stays synchronous (`UPDATE_TIMEOUT=3860`, `@restart_pending`,
`on_restart` untouched); progress becomes visible during flight via
`/control/status` (already polled at 1 s while `busy`). No SSE, no new endpoint,
no async POST.

Success criteria (from `09-CONTEXT.md`):

- `/control/status` carries an `update` block: `{ phase, phase_since,
  phase_elapsed, journal }` during the update, plus `log_tail` only in `failed`.
- The Daemon holds the update state (`@update_state` + own `@update_mutex`),
  resets it at `run_update` start, closes it at terminal; `status_reply` exposes
  the block while `run_update` holds the busy lock (separate mutexes, no deadlock).
- `Updater#update` emits per-gem step events via optional callback kwarg
  `on_step:` (default nil → no-op) and preserves the `gem_install` stderr tail
  in the failure hash (`failed: {gem, code, log}`); never-raises contract and
  codes unchanged; `gem_install` signature unchanged.
- `controls.js` `update()` holds `busy` until the status `update` block is
  terminal (`done`/`failed`) or absent (finished/restart), else releases;
  `updateMessage` unchanged; 1 s cadence inherited from `busy`.
- `InfoView` shows a progress panel (current phase, elapsed, timestamped steps,
  `log_tail` on failure) inside the existing `.update-card`; `derive.js` gains
  `UPDATE_STEP_LABELS`/`updateStepLabel` (+ phase labels); no server text/class
  outside those whitelists.
- Phase 8 stays intact: `ControlsView`/`isTransient`/`ENGINE_STEP_LABELS` no
  regression; switch `State` column unchanged.

## Locked decisions (09-CONTEXT.md — do not reopen)

1. Async + polling WITHOUT async-ising the POST (synchronous contract kept).
2. Journal lives on the Daemon (`@update_state` + own mutex), NOT on Updater
   (rebuilt per call at server.rb:282).
3. `log_tail`: raw `gem install` stderr, bounded 2048 bytes, failure-only,
   UTF-8 safe (`byteslice(-2048..).scrub`) — same regime as switch. The
   no-token/URL/path tension is reserved for the phase security review (T-09-SC),
   NOT arbitrated here.
4. No disk persistence (memory only; restart wipes it via `on_restart` anyway).
5. Updater emits via optional `on_step:` callback; never-raises contract and
   codes unchanged; `update` captures stderr into `failed: {gem, code, log}`.
6. Frontend: panel inside existing `.update-card`, `aria-label="Update progress"`,
   NO `aria-live`; reuse `.progress-panel`/`.log-tail` CSS from phase 8;
   `derive.js` whitelists; `controls.js` busy held to terminal; `updateMessage`
   unchanged.
7. Do NOT touch: `router.rb` `enrich_status`, `supervisor.rb`, `/control/settings`
   (phase 7), `BACKENDS`, action allowlist, audit log (codes only), `ControlsView`.

## Verified facts (do not re-search)

- `lib/citri/dashboard/server.rb`: `run_update` (l.279-306) synchronous under the
  `@mutex` busy lock via `ActionGuard.call(UPDATE_TIMEOUT, nil)` (l.282);
  `UPDATE_TIMEOUT = 3860` (l.41); `status_reply` (l.249-258) payload
  `{ok, action, busy, backends, recent}` — no `update` field today;
  `handle_request` answers `status` BEFORE `try_lock` (l.182 vs l.194) → status
  readable while update holds the busy lock; `@restart_pending`/`maybe_restart`
  (l.288, l.312-327) and `on_restart` (l.641) unchanged; `Daemon#initialize`
  mutexes (l.75-79); `audit` (l.468-495) codes only; `trunc` (l.521-525).
- `lib/citri/dashboard/updater.rb`: `update` (l.54-89) no persistent state;
  `ok, _err = @install.call(path)` (l.73) discards stderr; failure hashes at
  l.62, l.65-66, l.75-76, l.79-80; `gem_install` returns `[ok, err[0, 200]]`
  (l.112-150, cap at l.147) — so a real `failed[:log]` is ≤ 200 chars; the 2048
  bound is a guard only; `INSTALL_TIMEOUT_S = 900` (l.33); `BASE_GEMS` (l.24);
  `fetch_gem` codes `metadata_failed`/`download_failed` (l.157-177).
- `frontend/src/lib/controls.js`: `update()` (l.160-191) busy during round-trip,
  releases in `finally` + `refresh()`; `nextPollMs` 1 s while busy (l.42-44);
  `holding` flag exists (l.33) for action busy-hold; refresh catch branch skips
  release when `pendingKind === 'update'` (l.101); `updateMessage` three messages
  (l.176-184); `state` shape frozen (l.287) — no new field allowed.
- `frontend/src/lib/InfoView.svelte`: `.update-card` (l.82-97), confirm dialog +
  `controls.update()` (l.87-95), `updateMessage` `role="status" aria-live="polite"`
  (l.96 — existing, untouched), `canUpdate` (l.15).
- **`controls.svelte.js` needs NO change**: `+page.svelte:119` passes the whole
  `controls` object to `InfoView`, and `controls.data` already exposes the status
  snapshot — the update block arrives as `controls.data.update` (CONTEXT Q9.5
  "vérifier au plan" → resolved: nothing to forward).
- `frontend/src/lib/derive.js`: `whitelistLabel` own-property pattern
  (l.53-54), `ENGINE_STEP_LABELS`/`stepLabel` (l.46-62), `EM_DASH`, `timeLabel`
  (l.154), `fmtUptime` (l.162) exist; `PHASE_LABELS`/`phaseLabel` (l.121, l.233)
  are the live vocabulary — never reuse those names.
- `frontend/src/app.css`: `.progress-panel` (l.278) and `.log-tail` (l.283)
  already exist from phase 8 → **zero CSS delta** for this phase.
- `lib/citri/router.rb`: `LOG_TAIL_MAX = 2048` (l.238) + bounded scrub pattern
  `byteslice(-LOG_TAIL_MAX..).scrub` (l.290) — reuse the regime, not the code
  (daemon-side helper, `enrich_status` untouched).
- Tests: `test/updater_test.rb` (fully injected `http_get`/`install`, fake gems);
  `test/server_test.rb` update section l.737-935 (`FakeUpdater` l.740-754 — its
  `update` takes no kwargs today; `update_daemon` helper l.756-766; `request_on`
  l.768-775); `frontend/test/controls.test.js` update tests l.622-669;
  `frontend/test/info-view.test.js` (static source assertions incl. existing
  `aria-live="polite"` check at l.43-53 — panel assertions must not conflict);
  `frontend/test/derive.test.js` (whitelist tests live here per 08-03 precedent).
- `frontend/package.json`: `npm test` = `node --test "test/*.test.js"`;
  `npm run build` = vite build (SvelteKit 3, no svelte.config.js).
- `lib/citri/dashboard/build/` is **gitignored** (`.gitignore:8`, R-07,
  CHANGELOG "build stays gitignored"): the local rebuild after frontend changes
  is a verification prerequisite for `rake test` (`test/dashboard_build_test.rb`
  reads the build root), not a commit. CI builds it at release time.

## Decisions taken by this plan (CONTEXT deferred these)

1. **Ruby helper shape (server.rb, private, always under `@update_mutex`):**
   - Constants: `UPDATE_JOURNAL_MAX = 20`, `UPDATE_LOG_TAIL_MAX = 2048`,
     `UPDATE_PHASES = %w[installing failed done].freeze`.
   - `reset_update_state` — `@update_state = { phase: 'installing',
     phase_since: Time.now.to_i, journal: [{ ts: Time.now.to_i, step: 'installing',
     detail: nil }] }` (initial step `installing`, no detail).
   - `note_update_step(gem, step, detail)` — appends
     `{ ts: Time.now.to_i, step: step.to_s, detail: <code string[0,64] or nil> }`,
     **replaces** the array (`(old + [item]).last(UPDATE_JOURNAL_MAX)`), never
     mutates in place; whole body wrapped `rescue StandardError; nil` (callback
     never raises, even if the Daemon side misbehaves).
   - `close_update_state(ok:, code: nil, log: nil)` — success: `phase = 'done'`;
     failure: `phase = 'failed'` + journal step `failed` (detail = code) +
     `@update_state[:log_tail]` = bounded tail when `log` is a String.
   - `update_state_payload` — under `@update_mutex`, returns nil when
     `@update_state` is nil; else a copy with string keys: `phase` (only when in
     `UPDATE_PHASES`), `phase_since`, `phase_elapsed` (`[Time.now.to_i -
     phase_since, 0].max`, nil when `phase_since` not Numeric), `journal`
     (symbol→string keys, Array-guarded), `log_tail` (only when `phase == 'failed'`
     and the stored value is a String; re-bounded `byteslice(-UPDATE_LOG_TAIL_MAX..)
     .scrub` as a guard, nil when empty).
2. **`run_update` wiring:** reset before the guard; callback
   `->(gem, step, detail) { note_update_step(gem, step, detail) }` passed as
   `on_step:` kwarg to `(@updater || Updater.new).update`; terminal close in all
   exits — success → `close_update_state(ok: true)`; failure path →
   `close_update_state(ok: false, code:, log: failed[:log])`; `TimeoutError`
   rescue → `close_update_state(ok: false, code: 'timeout')`; `StandardError`
   rescue → `close_update_state(ok: false, code: 'update_failed')`. Audit,
   replies, `@restart_pending`, `maybe_restart`, `on_restart` byte-unchanged.
3. **Updater emission points** (`update(on_step: nil)`), via private
   `emit_step(on_step, gem, step, detail)` (`on_step` nil → return; call wrapped
   `rescue StandardError; nil` — Updater never raises because of the callback):
   - `fetching` (detail nil) before `fetch_gem`;
   - `verifying` (detail nil) after SHA-256 match, before `File.write`;
   - `installing` (detail nil) before `@install.call`;
   - `ready` (detail nil) after `installed << {gem, version}`;
   - `failed` (detail = code) on every failure path, immediately before the
     failure hash return: `metadata_failed`, `download_failed`,
     `checksum_mismatch`, `install_failed` (both the not-ok and the rescue path).
   - `ok, err = @install.call(path)` (drop the `_`); not-ok path returns
     `failed: { gem:, code: 'install_failed', log: err }` (raw stderr, capped at
     200 by `gem_install` itself); the rescue path keeps `install_failed` WITHOUT
     `:log` (no process output); `metadata_failed`/`checksum_mismatch`/
     `download_failed` keep their hashes byte-unchanged (no `:log` key).
4. **Frontend whitelists (derive.js):**
   - `UPDATE_STEP_LABELS` (frozen, 5 keys): `fetching: 'Fetching'`,
     `verifying: 'Verifying'`, `installing: 'Installing'`, `ready: 'Ready'`,
     `failed: 'Failed'`; `updateStepLabel(step)` via existing `whitelistLabel`.
   - `UPDATE_PHASE_LABELS` (frozen, 3 keys): `installing: 'Installing'`,
     `failed: 'Failed'`, `done: 'Complete'`; `updatePhaseLabel(phase)` same.
   - Nothing else in derive.js touched.
5. **`controls.js` busy mechanics (minimal reuse of `holding`):** in `update()`,
   after the POST resolves 2xx set `holding = true` (busy stays, `pendingKind`
   stays `'update'`, cadence stays 1 s); non-2xx and rejection keep today's
   immediate release. In `refresh()`'s success branch, extend the existing hold
   release: `if (holding && (pendingKind === 'update' ? !updateActive(data.update)
   : !isTransient(data.backends)))`. Local helper in controls.js (not exported):
   `updateActive(update)` → true when `update` is a non-null object whose `phase`
   is NOT `'done'` and NOT `'failed'` (absent block → false → release: finished
   or restart wiped the state). The catch branch keeps its current
   `pendingKind !== 'update'` guard as-is — `daemonDown` releases busy per the
   CONTEXT edge case. No new state field, no new timer, no AbortController,
   `updateMessage` untouched. `ponytail:` comment on `updateActive`: terminal set
   hardcoded here mirrors the server `UPDATE_PHASES` whitelist; move to derive.js
   only if a fourth phase ever appears.
6. **Panel placement & markup (InfoView.svelte):** inside `.update-card`, after
   the `updateMessage` paragraph (l.96). Derivations:
   ```js
   const updateBlock = $derived(controls && controls.data ? controls.data.update : null);
   const journal = $derived(Array.isArray(updateBlock?.journal) ? updateBlock.journal : []);
   const logTail = $derived(typeof updateBlock?.log_tail === 'string' ? updateBlock.log_tail : '');
   ```
   Markup (phase-8 pattern, 08-UI-SPEC §3 shape):
   ```svelte
   {#if updateBlock && (journal.length > 0 || logTail !== '')}
     <section class="progress-panel" aria-label="Update progress">
       <p class="progress-title">{updateBlock.phase === 'done' ? 'Update — restarting' : 'Update progress'}</p>
       <p class="side-line num">Phase: {updatePhaseLabel(updateBlock.phase)} · {fmtUptime(updateBlock.phase_elapsed)}</p>
       <ol class="progress-steps">
         {#each journal as e (e.ts + e.step)}
           <li class="num">
             {timeLabel(e.ts)} {updateStepLabel(e.step)}{e.detail ? ` — ${e.detail}` : ''}
           </li>
         {/each}
       </ol>
       {#if updateBlock.phase === 'failed' && logTail !== ''}
         <pre class="log-tail">{logTail}</pre>
       {/if}
     </section>
   {/if}
   ```
   Imports added to the existing `#lib/derive.js` line: `updateStepLabel`,
   `updatePhaseLabel`, `fmtUptime`, `timeLabel` (`EM_DASH` already imported).
   No `aria-live` on the panel (the existing `updateMessage` `role="status"`
   stays); no new CSS; no change to confirm dialog, button, `canUpdate`.
7. **CHANGELOG.md:** one `### Added` line under Unreleased: update progress —
   per-gem step journal in `/control/status` (`phase`/`journal`/`log_tail` on
   failure), 1 s polling with `busy` held until terminal, and the Info update
   progress panel.
8. **Bundle rebuild (verification prerequisite, not a commit):** after the
   frontend tasks, `npm run build` in `frontend/` then
   `rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build &&
   cp -R build/. ../lib/citri/dashboard/build/` (README recipe) so
   `test/dashboard_build_test.rb`/`proxy_test.rb` read the new bundle. The
   directory is gitignored (R-07) — do NOT `git add -f` it unless the PO
   overrides that decision (flagged in Open questions).
9. **Test placement:** updater tests in `test/updater_test.rb`; daemon/status
   tests in `test/server_test.rb` (extend `FakeUpdater` with `update(on_step: nil)`
   — it must accept the kwarg or the daemon call raises ArgumentError into the
   `update_failed` path); derive tests in `frontend/test/derive.test.js`;
   controls tests in `frontend/test/controls.test.js`; panel static assertions in
   `frontend/test/info-view.test.js` (per 08-03 precedent: page-static checks go
   to the existing per-view suite).

## Contract tables

### Update block in `/control/status` (daemon → client)

Present only when `@update_state` is non-nil (during and shortly after an
update; wiped on process restart):

```json
{ "update": {
    "phase": "installing | failed | done",
    "phase_since": 1735392000,
    "phase_elapsed": 42,
    "journal": [ { "ts": 1735392001, "step": "fetching", "detail": null } ],
    "log_tail": "…stderr, ≤ 2048 bytes, scrubbed UTF-8…"   // failed only
} }
```

- `journal` ≤ 20 entries, ring buffer; steps (closed whitelist, 5):
  `fetching`, `verifying`, `installing`, `ready`, `failed`.
- `detail` is always a server-fixed code (`metadata_failed`, `download_failed`,
  `checksum_mismatch`, `install_failed`, `timeout`, `update_failed`) — never raw
  engine output, pid, path or free text.
- `log_tail` only in `failed`, only from `failed[:log]`, bounded + scrubbed.

### Emission order per gem (Updater)

| Outcome | Steps emitted (detail) | `failed` hash |
|---|---|---|
| success | `fetching` → `verifying` → `installing` → `ready` | — |
| metadata failure | `fetching` → `failed` (`metadata_failed`) | `{gem, code}` (no `:log`) |
| download failure | `fetching` → `failed` (`download_failed`) | `{gem, code}` (no `:log`) |
| sha mismatch | `fetching` → `failed` (`checksum_mismatch`) | `{gem, code}` (no `:log`) |
| install not-ok | `fetching` → `verifying` → `installing` → `failed` (`install_failed`) | `{gem, code, log: err}` |
| install raises | `fetching` → `verifying` → `installing` → `failed` (`install_failed`) | `{gem, code}` (no `:log`) |
| daemon timeout (ActionGuard) | daemon closes `failed` (`timeout`), no `:log` | n/a (reply 504) |

Multi-gem: the sequence repeats per gem in `default_gems` order; earlier gems
keep their `ready` entries when a later gem fails (partial `installed` preserved).

---

## Wave 1 — Backend (2 tasks, disjoint files; serial: 09-01 then 09-02)

### Task 09-01 — Updater: `on_step:` callback + stderr capture in `failed[:log]`

- **Worktree:** `09-updater` (branch from `feat/update-log-tail`).
- **Files:** `lib/citri/dashboard/updater.rb`, `test/updater_test.rb`. — **R-40**
- **TDD RED:** add the tests below; run
  `ruby -Ilib -Itest test/updater_test.rb` in Docker `ruby:3.3` and confirm
  failures (no `on_step` kwarg → ArgumentError; `failed[:log]` missing). Commit
  `test(09-01): pin updater step callback and failure stderr capture`.
- **GREEN implementation** (plan decisions 3):
  - `def update(on_step: nil)` — signature-only change; all existing callers
    (positional-none) keep working; `gem_install`, `fetch_gem`, `default_gems`,
    `catalog_engine_gems`, constants untouched.
  - Private `emit_step(on_step, gem, step, detail)` with the never-raise rescue.
  - Emission points exactly per the contract table above; drop `_err` at l.73 and
    thread it into the not-ok failure hash only.
- **Tests to add in `test/updater_test.rb`:**
  1. `on_step` order, single gem success: collected `[fetching, verifying,
     installing, ready]` with `detail` nil and gem names.
  2. `on_step` order, two gems (first ok, second install-fails): full sequence
     per gem in order; failing gem ends `failed`(`install_failed`).
  3. Failure codes emit `failed` with the code as detail and no `ready`:
     `metadata_failed` (no install call), `download_failed`, `checksum_mismatch`.
  4. `failed[:log]`: fake install returning `[false, 'gem install stderr']` →
     `result[:failed][:log] == 'gem install stderr'`; install-raises rescue path →
     `failed[:log]` key ABSENT; `metadata_failed`/`checksum_mismatch` hashes have
     no `:log` key (assert exact hash equality as existing tests do).
  5. Callback safety: `on_step` lambda raising → `update` still returns the
     contract hash (never raises); `on_step` omitted → behavior identical to
     today (existing suite unchanged, signature backward-compatible).
- **Verification:** targeted suite green, then full `rake test` in Docker. Commit
  `feat(09-01): updater step callback and install stderr capture`.

### Task 09-02 — Daemon: `@update_state`, journal feeding, `status_reply` block

- **Worktree:** `09-daemon` (branch from merged 09-01 result; contract dependency
  on the `on_step:` kwarg name, no shared files).
- **Files:** `lib/citri/dashboard/server.rb`, `test/server_test.rb`. — **R-41**
- **TDD RED:** add the tests below; `ruby -Ilib -Itest test/server_test.rb` fails
  (status payload has no `update` key). Commit
  `test(09-02): pin update status block, journal bounds and audit cleanliness`.
- **GREEN implementation** (plan decisions 1-2):
  - Constants `UPDATE_JOURNAL_MAX`, `UPDATE_LOG_TAIL_MAX`, `UPDATE_PHASES`;
    `@update_mutex = Mutex.new` and `@update_state = nil` in `initialize`.
  - Helpers `reset_update_state`, `note_update_step`, `close_update_state`,
    `update_state_payload` exactly per decision 1.
  - `run_update`: reset before `ActionGuard.call`; pass the callback kwarg;
    close terminal in all four exits (ok / failure / timeout / StandardError).
    Audit calls, reply shapes, `@restart_pending`/`maybe_restart` untouched.
  - `status_reply`: add `'update' => update_state_payload` only when non-nil
    (key absent otherwise — payload byte-identical outside updates).
- **Tests to add in `test/server_test.rb`:**
  1. **In-flight visibility:** `FakeUpdater` extended with
     `update(on_step: nil)` that invokes `on_step` (fetching/ready) then blocks on
     a Queue; run the POST in a thread; while blocked, a `status` request returns
     `update: { phase: 'installing', journal }` with a non-empty journal and
     `phase_elapsed` Numeric (before/after `Time.now.to_i` window); release →
     after the POST completes, status shows `phase: 'done'`, no `log_tail`.
     (This also proves `status_reply` answers while the busy lock is held.)
  2. **Failure with tail:** `FakeUpdater` returning
     `{ok: false, installed: [], failed: {gem: 'citri', code: 'install_failed',
     log: 'x' * 3000}}` → status `update.phase == 'failed'`, `log_tail` present,
     `log_tail.bytesize <= 2048`, `log_tail.encoding == Encoding::UTF_8`
     (invalid-byte input: use a deliberately broken UTF-8 string and assert no
     raise + valid encoding), journal last step `failed` detail `install_failed`.
  3. **Absent outside updates:** fresh daemon → status payload has NO `update`
     key; `done` state → no `log_tail` key (nil/absent).
  4. **Audit cleanliness:** after a failure with a 3000-char log, the audit
     `recent` entry `error` equals `"citri: install_failed"` (truncated code only)
     and contains neither the log content nor the token.
  5. **Timeout path:** `FakeUpdater` sleeping past a tiny `guard:` → reply code
     `timeout`; status afterwards shows `phase: 'failed'` (detail `timeout` in
     journal) or no block — assert whichever the implementation lands on and pin
     it (decided: `failed` with detail `timeout`, per decision 2).
  6. **Reset on second run:** two sequential updates → journal of the second run
     does not contain the first run's steps (reset works).
  7. Existing update tests (success/confirm/backend-ignored/failure/raising/busy/
     bad-token, l.777-935) stay green with the extended `FakeUpdater` signature.
- **Verification:** targeted suites + full `rake test`. Commit
  `feat(09-02): daemon update state, journal and status block`.

---

## Wave 2 — Frontend derive foundation (1 task)

### Task 09-03 — `derive.js`: update step/phase whitelists

- **Worktree:** `09-derive`.
- **Files:** `frontend/src/lib/derive.js`, `frontend/test/derive.test.js`. —
  **R-42** (label half)
- **TDD RED:** add the derive tests; `node --test test/derive.test.js` fails
  (missing exports). Commit `test(09-03): pin update step and phase labels`.
- **GREEN implementation** (plan decision 4): `UPDATE_STEP_LABELS` (5 frozen
  keys), `UPDATE_PHASE_LABELS` (3 frozen keys), `updateStepLabel`,
  `updatePhaseLabel` via the existing `whitelistLabel`. `PHASE_LABELS`,
  `ENGINE_STEP_LABELS`, `isTransient*`, everything else untouched.
- **Tests to add in `frontend/test/derive.test.js`:**
  - `UPDATE_STEP_LABELS` exactly 5 frozen keys, each exact label;
    `updateStepLabel` returns them; unknown/`undefined`/`'toString'`/number →
    `EM_DASH`.
  - `UPDATE_PHASE_LABELS` exactly 3 frozen keys (`installing: 'Installing'`,
    `failed: 'Failed'`, `done: 'Complete'`); same fallbacks.
- **Verification:** `node --test test/derive.test.js` green (from `frontend/`).
  Commit `feat(09-03): update step and phase label whitelists`.

---

## Wave 3 — Frontend controls + view (2 tasks; serial: 09-04 then 09-05)

### Task 09-04 — `controls.js`: `update()` busy held to terminal update state

- **Worktree:** `09-controls` (branch from merged 09-03; no derive import
  needed — the terminal check is local — but keep the order for clean merges).
- **Files:** `frontend/src/lib/controls.js`, `frontend/test/controls.test.js`. —
  **R-43**
- **TDD RED:** add the controls tests; `node --test test/controls.test.js` fails
  (busy released immediately even with a non-terminal update block). Commit
  `test(09-04): pin update busy hold until terminal state`.
- **GREEN implementation** (plan decision 5): local `updateActive(update)`
  helper; `holding = true` on 2xx in `update()`; extended release condition in
  `refresh()`'s success branch keyed on `pendingKind === 'update'`. Nothing else
  in controls.js changes: `action()`, `requestJson`, settings, `state` shape,
  `updateMessage` messages all untouched.
- **Tests to add in `frontend/test/controls.test.js`** (keep all phase-8 switch
  tests and the existing update tests green; the existing "busy false after
  await p" test at l.622-644 uses a status without an update block → still
  releases, stays green):
  1. Held: POST 2xx + confirmation/status showing `update: {phase: 'installing'}`
     → after `await p`, `busy === true`, `pendingKind === 'update'`; a later poll
     (advance fakeClock 1000) returning `update: {phase: 'done'}` → `busy ===
     false`, `pendingKind === null`.
  2. Held until absent: confirmation status WITHOUT an `update` key (restart
     wiped it) → `busy === false` after the next poll.
  3. Terminal failure: `update: {phase: 'failed', log_tail: '…'}` → released.
  4. Cadence: while the update is held, next poll armed at 1000 ms (advance 1000
     → poll fires); after release → 5000 ms.
  5. `daemonDown` while held: status refresh failing → `busy === false`,
     `daemonDown === true` (catch-branch behavior unchanged).
  6. Non-2xx and rejection: unchanged immediate release + existing messages
     (re-assert, no regression).
  7. No regression: `action()`/switch busy-hold tests, `requestJson` single
     definition, settings tests.
- **Verification:** `node --test test/controls.test.js test/derive.test.js`
  green. Commit `feat(09-04): hold update busy until terminal update state`.

### Task 09-05 — `InfoView` progress panel + CHANGELOG + bundle rebuild

- **Worktree:** `09-view` (branch from merged 09-03; 09-04 shares no files).
- **Files:** `frontend/src/lib/InfoView.svelte`, `frontend/test/info-view.test.js`,
  `CHANGELOG.md`; plus the local bundle rebuild into
  `lib/citri/dashboard/build/` (verification artifact, not committed). —
  **R-42** (panel half) + **R-43** (bundle/tests)
- **TDD RED:** add the static assertions; `node --test
  test/info-view.test.js` fails (no panel). Commit
  `test(09-05): pin update progress panel in InfoView`.
- **GREEN implementation** (plan decisions 6-8): panel exactly per the markup
  contract above, placed after the `updateMessage` paragraph inside `.update-card`;
  imports extended on the existing derive import line; zero CSS delta (reuse
  phase-8 `.progress-panel`/`.log-tail`); confirm dialog, button, `canUpdate`,
  `updateMessage` untouched; no `aria-live` added to the panel (the existing
  `role="status"` paragraph stays); no `controls.svelte.js` change. CHANGELOG one
  Unreleased `### Added` line.
- **Tests to add in `frontend/test/info-view.test.js`** (existing assertions must
  stay green — note the file already asserts `aria-live="polite"` for the
  updateMessage paragraph; new assertions target the panel only):
  - `aria-label="Update progress"` present; `<section class="progress-panel"`
    present; `{#each journal as e` present; `updateBlock.phase === 'failed'` +
    `<pre class="log-tail">{logTail}</pre>` present; title `Update — restarting`
    present.
  - The `#lib/derive.js` import line contains `updateStepLabel`,
    `updatePhaseLabel`, `fmtUptime`, `timeLabel`.
  - Hidden condition contains both `journal.length > 0` and `logTail !== ''`.
  - Source check: no raw `updateBlock.phase`/`e.step` interpolated as class or
    text outside the whitelisted helpers; the panel `<section>` carries no
    `aria-live` attribute (assert on the section substring, not the whole file).
- **Verification:** `node --test test/info-view.test.js`, then full frontend
  `npm test` and `npm run build`; rebuild the committed bundle root (README
  recipe, decision 8); then full Ruby `rake test` in Docker as the phase gate
  (this exercises `dashboard_build_test` against the rebuilt bundle). Commit
  `feat(09-05): update progress panel, changelog and rebuilt bundle`.

---

## Wave 4 — Artifacts (order: security → review → verification)

1. **Security review (T-09-SC):** produce `09-SECURITY.md` in the phase dir.
2. **Code review:** produce `09-REVIEW.md` (correctness, phase-8 non-regression,
   contract honesty).
3. **Verification:** full test gates + manual PO gate with captures
   (light/dark × busy/generating). Record results in `09-VERIFICATION.md`.

## `<threat_model>` (STRIDE — Phase 9)

| ID | Threat | Surface | Disposition |
|---|---|---|---|
| T-09-SC-1 | **Information disclosure (reserved):** `log_tail` exposes raw `gem install` stderr — typically paths (`/root/.gem/…`, `/tmp/…`) and RubyGems URLs — through `/control/status`, in tension with the "no token/URL/path in audit/error/reply" rule (info-update-release §audit). | `status_reply` `update.log_tail` | Mitigations shipped: bounded 2048 bytes + UTF-8 scrub, `failed`-only, memory-only, authenticated surface (token gate + bad_token), rendered escaped in `<pre>`, consistent with the switch `log_tail` already exposed raw. **The security review must explicitly confirm acceptability or demand a paths/URLs scrub; fallback = codes + journal only (CONTEXT non-goal lists it).** No scrub shipped in this phase (locked decision). |
| T-09-SC-2 | Spoofing / repudiation | audit, token | Unchanged: audit codes-only (`update_failed` short code, no stderr), token gate untouched; tests pin audit cleanliness (09-02 test 4). |
| T-09-SC-3 | Tampering | journal `detail`, frontend rendering | `detail` is server-fixed codes only (never raw output/pid/path); frontend renders steps/phases only through frozen whitelists (`updateStepLabel`/`updatePhaseLabel`, own-property lookup); Svelte escapes expressions; no dynamic classes from server strings. |
| T-09-SC-4 | Denial of service | state growth, polling | Journal ring-capped at 20, tail ≤ 2048 bytes, memory-only; no new endpoint; poll cadence unchanged (1 s already inherited from `busy`); `updateActive` release bounds the hold to the server state. |
| T-09-SC-5 | Elevation of privilege | update action | Unchanged: server-owned gem list, `confirm: true` required, `@mutex` serializes, no client-supplied paths/versions; ActionGuard budget unchanged. |
| T-09-SC-6 | Information disclosure via restart timing | `on_restart` | Unchanged: reply-before-restart ordering preserved; the update block is wiped with the process (no persistence). |

## Edge cases and failure modes

| Case | Behavior |
|---|---|
| Update succeeds | Phase `done`; reply `{ok:true, restart:true}`; `on_restart` fires 1 s later; block may vanish at restart → frontend releases busy on absent block. |
| Update fails (`metadata_failed`/`download_failed`/`checksum_mismatch`/`install_failed`) | Phase `failed`, step `failed` with code; `log_tail` only for `install_failed` (has process stderr); no restart; audit unchanged. |
| Update times out (3860 s guard) | ActionGuard kills the worker; reply 504 `timeout`; daemon closes state `failed` detail `timeout` (no `:log`); frontend releases busy on the reply. |
| Daemon down during update | `refresh()` fails → `daemonDown`, busy released (existing catch path, `pendingKind === 'update'` guard unchanged for the success-branch hold), panel keeps last data or hidden. |
| POST rejection (service exits before replying) | `updateMessage` reconnecting message; busy released (unchanged path). |
| Concurrent update | `busy` guard in `update()` + daemon `@mutex.try_lock` → single update at a time (unchanged). |
| `@update_state` at restart | Lost (memory only) — block disappears from status; no persistence (locked). |
| Partial install before failure | `installed` partial preserved in the hash; journal shows `ready` for passed gems, `failed` for the failing one; no restart, old gems active. |
| Journal > 20 steps | Ring buffer keeps the last 20. |
| Malformed `update` block (non-object, bad phase) | `updateActive` treats non-object/absent as inactive → release; `updatePhaseLabel`/`updateStepLabel` → `EM_DASH`; `log_tail` non-string → hidden. No crash, no raw server text. |
| Stale block after failed update | Server keeps `failed` state until the next update resets it — panel persists across 5 s polls (same retention regime as switch Q8.8). |

## Files touched

- Wave 1: 09-01 `lib/citri/dashboard/updater.rb`, `test/updater_test.rb`;
  09-02 `lib/citri/dashboard/server.rb`, `test/server_test.rb`.
- Wave 2: 09-03 `frontend/src/lib/derive.js`, `frontend/test/derive.test.js`.
- Wave 3: 09-04 `frontend/src/lib/controls.js`, `frontend/test/controls.test.js`;
  09-05 `frontend/src/lib/InfoView.svelte`, `frontend/test/info-view.test.js`,
  `CHANGELOG.md` (+ local bundle rebuild under `lib/citri/dashboard/build/`,
  gitignored — not committed).
- Planning: `.planning/phases/09-update-log-tail/09-PLAN.md` (this plan).
- Untouched: `frontend/src/lib/controls.svelte.js` (verified: `controls.data`
  already forwards the block), `frontend/src/app.css` (phase-8 classes suffice),
  `lib/citri/router.rb`, `lib/citri/router/supervisor.rb`, `/control/settings`,
  `BACKENDS`, action allowlist, audit log, `ControlsView`, `UPDATE_TIMEOUT`,
  `INSTALL_TIMEOUT_S`, `BASE_GEMS`, `default_gems`, `gem_install` signature.

## Ponytail scope notes (deliberate skips + upgrade path)

- **No scrub of `log_tail`** (locked; consistency with switch): raw stderr
  bounded + scrubbed-UTF-8 only. Security review may flip this; the fallback
  (codes + journal only) is a small `status_reply`-side change.
- **No async POST, no SSE, no new endpoint**: progress rides the existing
  1 s `/control/status` poll. Add streaming only if sub-second latency matters.
- **No disk persistence**: memory ring only, wiped by the update's own restart.
- **No new CSS**: `.progress-panel`/`.log-tail` reused from phase 8; `.update-progress`
  skipped entirely (CONTEXT allows "at most" — zero is allowed).
- **No `controls.svelte.js` change**: `controls.data.update` already flows to
  InfoView; a dedicated forwarded field would be dead code.
- **No `aria-live` on the panel** (1 s poll would spam SR users).
- **No client-side clock ticking / hard client timeout**: `phase_elapsed` is
  server-computed per poll; the POST verdict bounds the flow.
- **`updateActive` terminal set hardcoded in controls.js** (mirrors server
  `UPDATE_PHASES`): `ponytail:` comment names the ceiling — move to derive.js if
  a fourth phase appears.
- **`log_tail` realistically ≤ 200 chars** (`gem_install` caps stderr at 200):
  the 2048 bound is a defensive guard, not tuning. Raise the cap in
  `gem_install` only if truncated diagnostics bite in the field.
- **Tests extend existing suites only**; no new suite, no DOM framework
  (`npm run build` is the Svelte compile gate).

## Follow-ups (explicitly deferred)

- Security review disposition of T-09-SC-1 (confirm raw tail vs. scrub).
- `gem_install` 200-char stderr cap vs. 2048-byte bound mismatch (decide in the
  security review if longer tails are wanted).
- Stale `failed`/`done` block retention across later stable polls (kept, like
  switch) — reset-on-read policies only if the PO finds it confusing.

## Verification commands

Ruby (Docker `ruby:3.3`; no host Ruby; `-Ilib -Itest` required):

```bash
# targeted (Wave 1)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && \
   ruby -Ilib -Itest test/updater_test.rb && \
   ruby -Ilib -Itest test/server_test.rb"

# full suite (final gate — after the bundle rebuild)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

Frontend (from `frontend/`):

```bash
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
# targeted
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache node --test \
  test/derive.test.js test/controls.test.js test/info-view.test.js
# rebuild committed bundle root (verification prerequisite; gitignored, not committed)
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build &&
cp -R build/. ../lib/citri/dashboard/build/
```

Expected RED evidence before GREEN: 09-01 — ArgumentError on `on_step:`, no
`failed[:log]`; 09-02 — status payload lacks `update`; 09-03 — missing named
exports; 09-04 — busy false right after a held-update POST; 09-05 — no panel
strings in InfoView source.

## Manual PO gate (verification)

Captures light + dark themes, busy/generating state: update in flight (panel with
timestamped steps + advancing elapsed via the 1 s poll), failure (`failed` +
`log_tail` in `<pre>`), success (`done` title `Update — restarting` or block gone
after restart). Phase-8 ControlsView panel re-checked for no regression.

## Requirement coverage

| Requirement | Tasks |
|---|---|
| R-40 (step events + `failed[:log]`) | 09-01, 09-02 (journal) |
| R-41 (`update` block in `/control/status`, audit unchanged) | 09-02 |
| R-42 (InfoView panel + derive whitelist + visual verification) | 09-03, 09-05, PO gate |
| R-43 (busy held + tests + bundle rebuild) | 09-04, 09-05, verification gate |

## Gates (PO-owned, per AGENTS.md)

- Executor: branch/worktree commits only; no push, PR, merge, tag, release.
- PO: push/PR/merge to `dev`; the visual PO gate above; deploy remains separate.
- `commit_docs=false`: the planner does not commit; the parent commits the plan.