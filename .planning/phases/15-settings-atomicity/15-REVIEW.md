# Phase 15 REVIEW — Settings batch atomicity (execute:post gate)

date: 2027-01-01
reviewer: GSD review sub-agent (omnisleev/combo-review)
diff under review: `git diff ad24357..7585acf` (branch `feat/phase15-settings`, worktree `.worktrees/phase15-settings`)
scope: review-only. Planning artifacts (15-PLAN.md, 15-SUMMARY.md) read as context; line-by-line review targets are `lib/citri/dashboard/config.rb`, `lib/citri/dashboard/server.rb`, `test/config_test.rb`, `test/server_test.rb`, `test/router_test.rb`.

## VERDICT: APPROVE WITH NOTES

0 BLOCKER / 1 WARNING / 7 INFO. The implementation is correct, minimal and additive; all R-66/R-67 locked decisions are honored. The single WARNING is a traceability gap (plan-vs-implemented tests), not a code defect — fixable docs-only by the PM.

## Atomicity correctness (R-66, option (a)) — PASS

- `config.rb:147-151` — all keys validated against `KEYS + OPTIONAL` **before** the file-existence check and before any read: an invalid batch raises with zero I/O (tested: `test_set_keys_refuses_unknown_key_missing_conf_and_empty_batch`, conf byte-identical after refused batch).
- `config.rb:152-175` — staging is one `File.readlines` into memory; the target path is touched only by the final `File.rename` (`:174`). POSIX rename is atomic, so no intermediate state is ever observable in the conf.
- Failure paths:
  - tmp write failure (`Errno::ENOSPC` in test) → `rescue SystemCallError, IOError` → `Config::Error`; `ensure` deletes the possibly partially-written tmp (`File.exist?` guard) → no partial file, no orphan tmp. Tested with byte-identical assertion + `Dir.glob('*.tmp*')` empty.
  - rename failure (stubbed `ENOSPC`) → same rescue; tmp still exists → ensure deletes it; conf untouched. Tested.
  - read failure (`readlines` raising SystemCallError/IOError) → rescue fires before `tmp` is assigned; ensure's `tmp &&` guard is nil-safe. Conf untouched.
- No runtime mutation on failure is guaranteed structurally: `lib/citri/router.rb:243-259` mutates the six runtime fields only **after** `@settings_persist.call(changes)` returns; any `StandardError` maps to `500 {"error":"conf write failed","code":"conf_write_failed"}` (`:244-247`). Since `set_keys` raises before/at the only mutation point (rename), "500 = nothing written, nothing mutated" is truthful. Locked by `test_control_settings_loop_guard_persistence_failure_does_not_mutate` (now raising `Config::Error` — tighter than the old bare `RuntimeError`).

## set_key byte-identical claim — VERIFIED

`git diff ad24357..7585acf -- lib/citri/dashboard/config.rb` contains zero deleted lines; the diff adds `set_keys` strictly after `set_key`'s `ensure` block (`config.rb:180`). Single-key semantics, controls path and `config_test.rb:328-384` coverage unaffected — and now additionally locked by the new characterization test (`test_set_key_single_key_uses_one_rename_and_leaves_other_keys_untouched`, honestly declared RED-not-observable).

## Server persist lambda — PASS

- `server.rb:1040-1052`: six `updates` pairs appended behind the same `changes.key?` guards in the same fixed order (BUSY_STRICT, AUTO_SWITCH, AUTOUP_BACKENDS, LOOP_GUARD_ENABLED, THRESHOLD, SIMILARITY); ordering preserved by `set_keys` (replacement is order-independent per distinct key; missing keys are inserted contiguously in array order, `config.rb:165-169`). One `Config.set_keys(conf_path, updates)` call. Stale `# ponytail: ... not per batch` comment replaced with an accurate one-liner. No other server.rb change; router.rb diff empty (verified).
- Deviation 2 (executor) — VERIFIED CORRECT: the lambda writes `CITRI_AUTOUP_BACKENDS` (`server.rb:1045`), matching plan line 428 and the original code; `build_router` reads the same key (`server.rb:1040`, `conf.fetch('CITRI_AUTOUP_BACKENDS', ...)`). The corrected test expectation matches what the code actually writes. The plan's original `CITRI_DEFAULT_ENGINE` expectation was simply wrong.

## Test quality (R-67) — PASS with composition note (see W-1)

- Genuine RED exists and is honestly recorded: config batch tests fail with `NoMethodError` pre-change (SUMMARY: 2 failures + 2 errors); `test_build_router_persists_settings_batch_with_single_set_keys_call` fails on the old lambda (`set_key_calls` non-empty, `set_keys_calls` empty — SUMMARY re-created RED by temporarily restoring the old lambda).
- The old "partial-batch failure" failure mode (earlier keys written, later key fails) is structurally eliminated by the single-rename design; the tests pin every remaining failure surface (validation, write, rename) plus the router contract (500 + runtime unchanged). No test passes against unmodified code beyond the two declared characterization locks.
- minitest block-form `Object#stub` workaround is sound: all stubs use the documented `stub(name, block-value) do ... end` form with correct arity (`File.write` lambda absorbs the `mode:` keyword via `**opts`; rename/write stubs delegate to captured originals where needed). The inline note about the 5.25.5 blockless crash is accurate and useful.
- Wiring lock asserts the exact 6-pair updates array — this pins key order and guards, not just the call count. Good.

## Findings

### WARNING

**W-1 — Plan-vs-implementation traceability gap for 15-02's server-level tests (docs-only fix).**
15-PLAN.md (task 15-02) specified three server-level tests, including test 3 — "stub `File.rename` to fail on its second call, PUT three loop-guard fields, assert conf byte-identical through the **real persist chain**" — explicitly named "the primary genuine RED test for R-66/R-67 at server level". The implemented `test/server_test.rb` contains none of these three; instead there is one wiring-lock test stubbing `Config.set_keys`/`set_key` directly. Coverage of the R-67 *intent* is still achieved by composition (config-level single-rename + write/rename failure with byte-identical assertion; router-level failure → 500 + runtime unchanged; wiring lock), and the un-covered slice (a real `set_keys` failure flowing through the real persist lambda to a real conf) is arguably redundant given that composition. But 15-SUMMARY.md's "Deviations" section for 15-02 records only the minitest-stub and `CITRI_DEFAULT_ENGINE` items — this test redesign is unrecorded, and a future reader of 15-PLAN will look for tests that don't exist.
**Fix (recommended)**: PM adds a short "deviation 3" note to 15-SUMMARY.md stating that plan tests 1-3 were replaced by the single wiring-lock test, with the composition argument above. Optional (not required): add one server-level test stubbing `set_keys` to raise, asserting the real conf is byte-identical after a PUT — would close the last uncovered composition slice.

### INFO

**I-1 — `Gemfile.lock` modified (unstaged) in the worktree.** PM reported "worktree clean", but `git status` shows `modified: Gemfile.lock` (not part of `ad24357..7585acf`; almost certainly `bundle install` residue from verification). Discard it (`git checkout -- Gemfile.lock`) or leave explicitly uncommitted so it can't ride into a later commit.

**I-2 — `set_keys` docstring slightly overstates the failure contract.** "Any failure raises Config::Error" — a non-UTF-8 conf makes `File.readlines(mode: 'r:UTF-8')` raise `Encoding::InvalidByteSequenceError` (an `EncodingError`), which escapes uncaught. Inherited byte-identically from `set_key`'s identical rescue shape, and the server-level `rescue StandardError` still maps it to `500 conf_write_failed`, so the user-facing contract holds. Optional future widening (`rescue SystemCallError, IOError, EncodingError` in both writers); out of scope now (non-goal: no `set_key` changes).

**I-3 — Duplicate key inside one `updates` batch**: if the same key appears twice, the second pass re-replaces the already-replaced line — last value wins, no duplicate lines. The server lambda cannot produce duplicates (distinct `changes.key?` guards). Not worth defensive code.

**I-4 — Empty batch + missing conf ordering**: the `File.file?` check precedes `return nil if updates.empty?`, so an empty batch on a missing path raises "missing conf" rather than no-op. Unreachable from the server (router guards `!changes.empty?`); behavior is defensible either way. Note only.

**I-5 — Concurrent same-process writers share the tmp name** `path.<pid>.tmp` (pre-existing `set_key` shape, inherited). Harmless in this single-threaded server; flagging for awareness only. Similarly, the `rindex { KEY= }.to_i + 1` insert formula (insert at index 1 when no uppercase key line exists) is inherited unchanged from `set_key` — consistent, pre-existing quirk.

**I-6 — Ponytail lens: clean.** The diff is additive and minimal: one generalized writer replacing six sequential calls, no speculative abstractions, no deletable code. Staging duplication between `set_key`/`set_keys` is accepted per the plan's explicit lock (do not rewrite `set_key` to delegate). Note: `set_key` now has zero production callers (it was only ever used by the persist lambda); it stays as public Config API + test coverage, which the plan explicitly mandates — correct call, not debt.

**I-7 — Pre-existing full-suite caveat unchanged**: the 11 pre-existing failures/errors (missing frontend build artifacts: DashboardBuildTest/MiddlewareTest/ProxyTest) are unrelated to this phase and identical in kind to the plan's declared gemspec build-placeholder caveat. No action.

## Verification performed by reviewer

Static/logic review only, per the PM's instruction not to repeat independent verification: full diff read (`ad24357..7585acf`), `set_key` deletion check (zero deleted lines), router error-mapping read (`lib/citri/router.rb:225-260`), caller inventory (`set_key` has no remaining lib callers; `set_keys` called exactly once, `server.rb:1052`), plan/CONTEXT/SUMMARY cross-read. No Ruby re-run; PM's six-suite green run (config 30/225, server 127/549, router 94/542, loop_guard 17/109, sse 14/90, recorder 56/676) is accepted as evidence.

## Gate status

PM may proceed: commit this REVIEW.md (PM-owned), record the W-1 deviation note, then route to the PO gates (merge to `dev` remains PO). Reviewer performed no code changes, no commits, no push/PR/merge, no sub-delegation.
