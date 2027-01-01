# Phase 15 SUMMARY — Settings batch atomicity

Executor: GSD executor sub-agent (this session). Branch `feat/phase15-settings`, base `ad24357` (dev merge base), worktree `.worktrees/phase15-settings`.

## Commits (serial, atomic, explicit pathspec)

| Task | Commit | Message | Files |
|---|---|---|---|
| 15-01 | `7c0a93f` | feat(config): add atomic multi-key batch writer | `lib/citri/dashboard/config.rb`, `test/config_test.rb` (+196) |
| 15-02 | `a1bb3b8` | fix(server): persist settings batch atomically | `lib/citri/dashboard/server.rb`, `test/server_test.rb` (+46/−10) |
| 15-03 | `b8987ce` | test(router): lock loop-guard batch settings contract | `test/router_test.rb` (+27/−4) |

`lib/citri/router.rb` diff empty (verified before 15-03 commit). `Config.set_key` byte-identical (untouched). No push/PR/merge/tag/deploy performed.

## Task 15-01 — `Config.set_keys` (RED → GREEN)

- **RED (real)**: 30 runs, 181 assertions, 2 failures + 2 errors — all four batch tests fail with `NoMethodError: undefined method 'set_keys'`. Test 5 (`test_set_keys_refuses_cleanly_when_the_conf_cannot_be_written` adjacent characterization) passes pre-change — honest note: only 4 of the 5 batch tests had observable RED; the fifth was a characterization already green.
- **GREEN**: 30 runs, 225 assertions, 0 failures, 0 errors (Docker `ruby:3.3`, gems minitest 5.25.5 / rake / rack / rackup / webrick).
- Contract as planned: ordered `[key, value]` pairs, key validation vs `KEYS + OPTIONAL`, missing-conf guard, `nil` on empty batch, single in-memory `File.readlines` staging, single `tmp` write + single `File.rename`, `SystemCallError/IOError` → `Config::Error`, `ensure` tmp cleanup. Tests assert one rename per batch, byte-identical conf on write/rename failure, no leftover `.tmp` files.

## Task 15-02 — server persist lambda → one batch call (RED → GREEN)

- **RED (real, after test correction)**: 1 run, 3 assertions, 1 failure — `assert_empty set_key_calls` fails with all 6 per-key `set_key` calls recorded (batch empty). Produced by temporarily restoring the pre-change `server.rb` lambda (saved as patch, re-applied for GREEN).
- **GREEN**: single test 1 run / 6 assertions / 0 failures; full `test/server_test.rb` **127 runs, 549 assertions, 0 failures, 0 errors**.
- Deviations:
  1. **minitest 5.25.5 `Object#stub` without a block is broken** (`block[self]` on nil → `NoMethodError: undefined method '[]'`). The first RED attempt was caused by this harness bug, not the code. Test rewritten to the block form (`stub(...) do ... end`); noted inline in the test. Production code unaffected.
  2. Initial test expected `CITRI_DEFAULT_ENGINE`; the plan (line 428) and the original code both write `CITRI_AUTOUP_BACKENDS`. Test corrected to `CITRI_AUTOUP_BACKENDS` — code was right.
  3. **Test redesign (review W-1)**: the plan's 15-02 specified three server-level tests, including the "primary genuine RED" mid-batch rename-failure test through the real chain; the executor replaced them with a single wiring-lock test. R-67 intent is still covered by composition (config-level failure tests in 15-01 + router-level 500/runtime-unchanged tests + this wiring lock), but the redesign was not originally recorded here. Recorded per the execute:post review (15-REVIEW.md W-1). Optional follow-up: one server-level test stubbing `set_keys` to raise, asserting a byte-identical conf.
- Six `updates` pairs in original order/guards; stale ponytail comment removed; one-line comment added. No other server.rb change.

## Task 15-03 — router contract lock (characterization, no RED)

- **RED not observable** — expected for a characterization task (Phase 13/14 precedent): both changes pass immediately against unmodified `lib/citri/router.rb`. Recorded honestly per plan.
- Added `test_control_settings_put_loop_guard_three_fields_persists_in_one_call` (deliberate overlap with the round-trip test — the existing test was NOT deleted or merged, per plan) and strengthened `test_control_settings_loop_guard_persistence_failure_does_not_mutate` (raises `Citri::Dashboard::Config::Error`, asserts exact 500 body `{ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }`, and all three loop-guard fields unchanged via GET).
- **Verify**: `test/router_test.rb` **94 runs, 542 assertions, 0 failures, 0 errors**. (One pre-existing Minitest 6 deprecation warning at `router_test.rb:504`, unrelated.)

## Full suite (`rake test`)

**580 runs, 3337 assertions, 7 failures, 4 errors.** All 11 are the pre-existing missing-frontend-build caveat: `DashboardBuildTest` (8: no committed `lib/citri/dashboard/build/index.html`), `MiddlewareTest` (1: build root ENOENT), `ProxyTest` (2: 404 on index/immutable assets). None involve `config_test`, `server_test`, or `router_test` settings tests. Caveat reported per plan; no frontend files touched.

## Final state

- `git diff --stat ad24357..HEAD`: 6 files, +895/−14 (plan + 3 task commits + this SUMMARY).
- `git status`: clean after SUMMARY commit.
- Branch not pushed; merge to `dev` remains a PO gate.