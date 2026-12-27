# 08-REVIEW — phase 8: default-engine switch UX (supervisor journal + progress panel)

- Reviewed by: reviewer agent (gsd-code-review, standard depth, ponytail over-engineering pass)
- Scope: `git diff 11b4b05..ae77484` (14 files, +1331/−72)
- Verdict: **REQUEST-CHANGES** (1 blocking finding, 3 minor, 3 info)
- Findings below are ranked; every claim was verified against source or by re-running the verification commands.

## Verification (independently re-run)

Docker `ruby:3.3`, gems installed per plan (`minitest:5.25.5`, `rake`, `rack`, `rackup`, `webrick`):

| Suite | Result |
|---|---|
| `ruby -Ilib -Itest test/router_supervisor_test.rb` | 28 runs, 230 assertions, 0 failures, 0 errors, 0 skips |
| `ruby -Ilib -Itest test/router_test.rb` | 64 runs, 337 assertions, 0 failures, 0 errors, 0 skips |
| `ruby -Ilib -Itest test/server_test.rb` | 103 runs, 426 assertions, 0 failures, 0 errors, 0 skips |
| `rake test` (full) | 435 runs, 2630 assertions, 0 failures, 0 errors, 0 skips |

Frontend (`NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache`): `npm ci` ok; `npm test` **175 tests, 175 pass, 0 fail**; `npm run build` succeeds ("✔ done").

Note on the previously reported missing-frontend-build failures: `frontend/build/` exists in this worktree, so `rake test` ran with no skips — and since `npm run build` succeeds from a clean `npm ci`, that failure mode is resolved by building, not by phase-8 code.

## Contract checks (all pass)

- **Daemon vocabulary untouched** — server `state_of` and router `derived_state` only map the 7 supervisor phases onto the existing `active|activating|inactive|failed` words; `status_reply`/`BACKENDS`/allowlist untouched.
- **No label collision** — `ENGINE_PHASE_LABELS`/`enginePhaseLabel` are new names; pre-existing `PHASE_LABELS`/`phaseLabel` (prefill/thinking/writing/tool_call) byte-identical.
- **phase_since single clock tick** — `transition` takes one `@clock.call` for both `phase_since` and the journal ts, under `@mutex`.
- **Journal capped/replaced, never mutated** — `(Array(entry[:journal]) + [item]).last(JOURNAL_MAX)` and `reset_journal` replace the array, so `entry.dup` snapshots in `status`/`statuses` stay stable; `JOURNAL_MAX=20`.
- **PO-2** — restart backoff `@sleep.call(backoff)` outside `@mutex`, with in-mutex re-check `entry[:state] == 'restarting'` → `{ok:false, code:'busy', error:'restart superseded'}`. Pinned by `test_restart_writes_restarting_and_releases_mutex_during_backoff` and `test_restart_superseded_by_stop_during_backoff_returns_busy_without_spawn`.
- **busy release rule + cadence** — `nextPollMs = (busy || isTransient(data?.backends)) ? 1000 : 5000`; only the current (non-superseded) refresh clears `inFlight` and arms the timer; success releases when `holding && !isTransient`; catch releases unless `pendingKind === 'update'`; action failure applied after the confirmation refresh.
- **Panel hidden-until-journal; log_tail only in failed** — view gates on `journal.length > 0 || logTail !== ''`; router emits `log_tail` only when `phase == 'failed'` and info carries a string, re-truncated to 2048; the view gates again on `phase === 'failed'`.
- **No scope creep** — diff touches exactly the plan's file table; no SSE, no new endpoint, no journal persistence, no log-file read, no new dependency or palette token, `settings`/`loadSettings`/`setSetting`/`update()`/`requestJson` semantics unchanged.

Known pre-existing/deferred items (per plan Follow-ups, not phase-8 regressions, not findings here): reaper/wait_ready duplicate `failed` write on natural child death, `setSetting` stale-error shape, requestJson dead guards, mutex-free reads of `@engines` in `restart`/`maybe_restart`/`mounted`/`shutdown!`.

## Findings

### Blocking

**B1 — PO-1 pid watcher dies on first poll when the supervisor has no entry yet** (Warning-severity, blocking because it defeats a locked PO decision on a supported path)

`lib/citri/dashboard/server.rb:935` — the watcher does:

```ruby
pid = @supervisor.status(backend)[:pid]
pid_box[0] = pid if pid
rescue StandardError
  break
```

`SupervisorRunner#status` returns `nil` for a backend with no table entry (`supervisor.rb`: `return nil unless entry`). `nil[:pid]` raises `NoMethodError`, which the `rescue StandardError → break` treats as fatal — the watcher exits. The watcher starts **before** `public_send(:apply)`, so for a `start` of a backend that has no supervisor entry yet (fresh boot with `CITRI_AUTOUP_BACKENDS` unset — which this very phase makes a supported config via the "None" default-engine option — or a switch target never started), the first poll races `start`'s entry creation. If the watcher wins the mutex first, it dies before the child spawns, `pid_box` stays empty, and a hung first start hits the 300 s guard without the child ever being killed — exactly the scenario PO-1 exists for. Tests pin the happy path only (their fake supervisor returns a hash with `:pid`; no nil-entry case exists).

Why blocking: PO-1 is a locked PO decision ("wire kill: pid_box watcher"); this path silently disables it, nondeterministically.

Smallest fix (one line):

```ruby
entry = @supervisor.status(backend)
pid_box[0] = entry[:pid] if entry && entry[:pid]
```

(or `pid = @supervisor.status(backend)&.[](:pid)`), keeping the existing `rescue → break`. Add one test: fake supervisor whose `status` returns `nil` on the first call and a pid on the second → watcher stays alive and writes the pid.

### Minor

**M1 — `maybe_restart` re-checks `state == 'restarting'` outside the mutex, then transitions without re-checking** (`lib/citri/router/supervisor.rb`, restart backoff block)
A concurrent `stop` landing between the fresh `entry = @engines[backend]` read and the `@mutex.synchronize { transition(entry, 'starting', …) }` can be overwritten to `starting` plus an unwanted spawn on a backend the user just stopped. Same TOCTOU class PO-2 closed for `restart` (which re-checks in-mutex); `maybe_restart` should match. Matches the plan's literal text, so it is a plan-level robustness gap, not an implementation deviation — but it is the same one-line pattern. Smallest fix: move the `entry[:state] == 'restarting'` check inside the synchronize block.

**M2 — `byteslice` tail can split a multibyte character → invalid UTF-8 → JSON generation error on `/control/status`** (`lib/citri/router.rb:290`)
`info[:log_tail].byteslice(-LOG_TAIL_MAX..)` cuts at a byte boundary; engine stdout is not guaranteed ASCII. An invalid-encoding string in the payload makes `JSON.generate` raise for the whole status reply. The supervisor's own seek-based 2048-byte read carries the same pre-existing risk; the new byteslice adds another split point on the guard path. Smallest fix: append `.scrub` to the tail (or slice by characters). Only triggers with a >2048-byte multibyte tail — hence Minor.

**M3 — `{#each journal as e (e.ts + e.step)}` can yield duplicate keys** (`frontend/src/lib/ControlsView.svelte`)
Journal ts has 1 s granularity and the journal is append-only: two `spawning` notes can land in the same epoch second (fast EADDRINUSE reserve/spawn/kill retries), producing duplicate Svelte each-keys (warning + DOM reuse). Locked verbatim in Q8.7, so recorded as Minor; smallest fix is composing the key with `e.detail` or the index.

### Info / nits

**N1 — dead kwarg** `note(entry, step, detail:, ts:)` — no caller ever passes `ts:` (verified across the file). Ponytail: drop the kwarg.

**N2 — orphaned comment** `frontend/src/lib/controls.js:193-200` — the HF14 comment block describing `loadSettings` now floats above `requestJson` after the insertion; move it back next to `loadSettings`.

**N3 — harmless hold leak** `controls.js` — if the confirmation refresh fails (daemonDown) after a 2xx POST, the catch releases `busy`, but the outer `.then` can still set `holding = true` from stale `data`. `holding` then lingers with `busy = false`; the next stable refresh clears it and the busy guard already governs the UI, so no user-visible effect. No fix needed; noted for the record.

## Over-engineering pass (ponytail)

Clean. New surface is proportionate to the locked contract: frozen whitelist maps, one shared `transition` helper, one `supervisor_fields` helper reused by both merge paths, zero new abstractions, zero speculative config. The only dead weight is the unused `ts:` kwarg (N1). The 50 ms poll in the watcher carries the required `# ponytail:` ceiling comment.

## Verdict

**REQUEST-CHANGES** — B1 only. M1–M3 and the nits can ride along in the same fix or be queued; none of them block.

## Confirmation (2026-12-27, fix commits 68a398d + a5fec62)

Re-reviewed `git diff ae77484..a5fec62` (4 files, +9/−7 fix + 3 test files +102/−1). Every finding was re-verified in source and each regression test was checked to fail against the pre-fix code path it pins.

| Finding | Fix location (verified in source) | Regression test (verified present) |
|---|---|---|
| B1 | `lib/citri/dashboard/server.rb:935-936` — `entry = @supervisor.status(backend)`; `pid_box[0] = entry[:pid] if entry && entry[:pid]`; `rescue → break` unchanged | `test/server_test.rb` `test_call_guarded_pid_watcher_survives_nil_entry_then_fills_pid_box` (`NilThenEntrySupervisor`: `status` returns nil on first call, entry+pid 4242 on second; asserts watcher survives, `pid_box` fills, thread exits cleanly) |
| M1 | `lib/citri/router/supervisor.rb:372-377` — backoff re-check `entry && entry[:state] == 'restarting'` moved inside `@mutex.synchronize` (with the `transition`) | `test/router_supervisor_test.rb` `test_maybe_restart_does_not_spawn_when_stop_flips_state_during_backoff` — blocks `stop` inside its first `@mutex.synchronize` (via a `reset_journal` hook) so state is still `restarting` when `maybe_restart` wakes; asserts `maybe_restart` is mutex-blocked before stop releases, then no spawn and final state `stopped` |
| M2 | `lib/citri/router.rb:290` — `byteslice(-LOG_TAIL_MAX..).scrub` | `test/router_test.rb` `test_control_status_log_tail_scrubs_split_multibyte_char_on_truncation` — 4096-byte tail with a `€` straddling byte 2048; asserts 200 + `valid_encoding?` + exact scrubbed content (U+FFFD + 2046 bytes) |
| M3 | `frontend/src/lib/ControlsView.svelte:154` — `{#each journal as e, idx (idx + ':' + e.ts + ':' + e.step)}` | `frontend/test/page-controls.test.js` updated markup assertion for the idx-prefixed key |

Fix-quality notes (all verified, none blocking):
- The M1 test genuinely pins the fix: with the old outside-mutex check, `maybe_restart` reads `restarting`, blocks on the mutex behind `stop`, then would transition to `starting` and spawn — the `spawns_before` assertion fails; with the fix it returns early. It additionally asserts the ordering (`sleep` status while stop holds the lock), so it can't pass vacuously.
- The B1 test reproduces the exact race: old code's `nil[:pid]` → `NoMethodError` → `break` kills the watcher before the entry appears, so `pid_box` stays nil and the assertion fails on the 2 s deadline.
- The M3 fix uses the index in the key, which cannot duplicate regardless of ts granularity; it's a markup-pattern test (consistent with that suite's style), not behavioral, but sufficient to lock Q8.7's intent.

### Verification re-run (independently executed, all at HEAD a5fec62)

Docker `ruby:3.3` (gems `minitest:5.25.5 rake rack rackup webrick --no-document`):

| Suite | Result |
|---|---|
| `ruby -Ilib -Itest test/router_supervisor_test.rb` | 29 runs, 235 assertions, 0 failures, 0 errors, 0 skips |
| `ruby -Ilib -Itest test/router_test.rb` | 65 runs, 340 assertions, 0 failures, 0 errors, 0 skips |
| `ruby -Ilib -Itest test/server_test.rb` | 104 runs, 428 assertions, 0 failures, 0 errors, 0 skips |
| `rake test` (full, after `rm -rf lib/citri/dashboard/build && cp -r frontend/build lib/citri/dashboard/build`) | 438 runs, 2642 assertions, 0 failures, 0 errors, 0 skips |

(+1 run / +5, +3, +2 assertions per targeted suite and +3 runs / +12 assertions on the full suite vs the pre-fix review — exactly the three new tests, no skips.)

Frontend (`NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache`): `npm ci` ok (exit 0); `npm test` **175 tests, 175 pass, 0 fail**; `npm run build` exit 0.

### Confirmation verdict

**APPROVE.** B1, M1, M2, M3 are all genuinely fixed and pinned by regression tests that fail without the fixes. The three non-blocking nits remain unaddressed by design of the fix scope and do not block: N1 dead `ts:` kwarg, N2 orphaned HF14 comment above `requestJson` in `frontend/src/lib/controls.js:193-200`, N3 harmless hold leak (no fix needed). N1/N2 can ride in any later touch of those files.
