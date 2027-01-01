# Phase 14 — Loop-guard attribution & fragmented egress — SUMMARY

**Branch**: `feat/phase14-loop-guard` (worktree `.worktrees/phase14-loop-guard`)
**Base**: `c341da9` (dev) → **HEAD**: `72f5837`
**Execution**: serial, TDD RED → GREEN per task, Ruby only via Docker `ruby:3.3`.

## Commits (atomic, explicit pathspecs)

| SHA | Task | Message |
|---|---|---|
| `f1a3794` | 14-01 | `fix(loop-guard): reassemble fragmented egress frames and expose request id` |
| `3b95c6c` | 14-02 | `fix(router): correlate loop-guard badges by response request id` |
| `72f5837` | 14-03 | `docs: loop-guard attribution and fragmented egress limits` |

## Task 14-01 — LoopGuard carry buffer, finish, request_id, sink on_id

Files: `lib/citri/router/loop_guard.rb`, `test/router_loop_guard_test.rb`.

**RED** (observed, before implementation): `17 runs, 89 assertions, 4 failures, 2 errors`.
- Errors (right reasons): sink `ArgumentError: wrong number of arguments (given 4, expected 2..3)` (no `on_id:` kwarg); `NoMethodError: undefined method 'request_id'`.
- Failures: fragmented SSE tool / fragmented JSON tool / fragmented SSE text window all `Expected: :stop, Actual: :continue`; finish-flush test `Expected: :continue, Actual: :stop` (old code processed the fragment eagerly).
- **Characterization honesty (plan 14-01 test 3)**: `test_egress_reassembles_fragmented_sse_text_window_across_writes` FAILED on unmodified code (`:continue` instead of `:stop`) — the RED was observable, contrary to the "may or may not fire accidentally" contingency. Recorded honestly; green after the carry buffer.

**GREEN** (observed): `17 runs, 109 assertions, 0 failures, 0 errors, 0 skips`.

**Implementation notes / deviations**:
- `Egress`: `@carry` buffer, complete newline-terminated lines sliced immediately; residual after last `\n` processed eagerly when not JSON-looking or already complete JSON, held otherwise; `finish` flushes the residual as one final unit; `reset` clears carry + `request_id`; `extract` sets `@request_id` once from the first non-empty String `payload['id']`.
- Eager plain-text residual processing kept deliberately with a comment (contract: a write split inside the `data: ` prefix is processed eagerly, not held) — not "fixed".
- Two implementation bugs found and fixed during GREEN (both caught by tests, recorded for honesty):
  1. `units << @carry` stored a reference then `@carry.clear` emptied the same object → `extract` saw empty strings; fixed with `@carry.dup`.
  2. Bare `:stop if @stopped` statement did not return from `feed`/`finish` (last expression `:continue` won) → fixed with `return :stop if @stopped`.
- `LoopGuardSink`: `on_id:` kwarg, `capture_id` after feed (before raising Stopped), `finish` flushes the detector and emits the synthetic stop sequence via shared private `stop_stream!`; second `finish` is a no-op.

## Task 14-02 — Router attribution by response request id; bounded ring

Files: `lib/citri/router.rb`, `test/router_test.rb`.

**RED** (observed, tests only): `93 runs, 471 assertions, 7 failures, 0 errors`.
- Failing (right reasons): interleaved A/B (live B badged by old pending mechanism), guarded-without-id (B badged), streaming attribution (row not badged), ring overflow (no warn, no attribution key), projection rewrite (live not badged), both exact-hash status tests (missing `attribution` key).
- Test-side fixes before RED counted: syntax errors in newly written tests (parenthesis mismatches) and two tests whose request body lacked `messages` (ingress fingerprint returns nil → never guarded); fixed so RED fails for the right reasons only.

**GREEN** (observed): `93 runs, 533 assertions, 0 failures, 0 errors, 0 skips`.
**Regression**: `test/router_loop_guard_test.rb` re-run after 14-02 → `56 runs, 676 assertions` combined with `test/sse_test.rb` + `test/recorder_test.rb`, 0 failures.

**Implementation**:
- `LOOP_GUARD_IDS_LIMIT = 50`; state `@loop_guarded_ids`, `@loop_guard_overflow`, `@loop_guard_overflow_warned`, `@loop_guard_mutex`; `@loop_guard_pending` DELETED (grep returns nothing).
- `prepare_loop_guard_request` → `[body, false]` / `[annotate(body), true]`; `routed_forward` destructures and passes `guarded:`.
- `guard_egress(result, guarded: false)`: callable branch builds the sink with `on_id` only when guarded, calls `body.call(sink)` then `sink.finish`, rescues `Stopped`; Array branch feeds `body.join`, calls `detector.finish` if not stopped, records `detector.request_id` when guarded, warns + marks observer stopped, returns `result` unchanged; outer `rescue StandardError → result`.
- `record_loop_guard_id(id)`: String/non-empty/bytesize≤256 guard; dedupe move-to-newest; shift oldest past the cap; overflow += 1; warn once `"citri-server: loop guard guarded-id cap (50) reached; oldest attribution dropped"`; under mutex; rescue → nil.
- `project_loop_guard(snap)`: pure projection — copies ids under mutex, badges matching `live` and `requests` rows; never adds/removes ids.
- `loop_guard_payload` gains additive `'attribution' => {limit, tracked, overflow}` read under the mutex; `enabled/ingress/egress` unchanged.

**Tests kept green unchanged**: `test_control_status_exposes_loop_guard_state_enabled_and_per_mode`, `test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`, `test_loop_guard_ingress_annotates_fifth_similar_prompt_when_enabled`, `test_loop_guard_egress_stream_writes_done_frame_and_closes_cleanly`.
**Contract-lock honesty**: rewritten `test_metrics_projection_marks_only_matching_guarded_request_and_live` drives a real guarded request (no `instance_variable_set`); its RED evidence comes from tests 1–4 (interleaving, no-id-leak, overflow, streaming).

## Task 14-03 — Narrow docs

Files: `docs/ARCHITECTURE.md`, `CHANGELOG.md`. No tests touched (docs-only).

- ARCHITECTURE.md data-flow items 5/6: guarded verdict + response-id attribution (never next-live-id), fragmented frame reassembly, trailing-fragment flush, eager plain-text residual contract.
- Metrics paragraph: projection badges by recorded guarded response id; bounded 50-entry ring; `loop_guard.attribution {limit, tracked, overflow}` on `/control/status`; honest limits — **not a hard stop** (buffered responses annotated/detected only and returned unchanged; streaming stop = synthetic `finish_reason: stop` + `data: [DONE]` + relay close, no upstream cancellation API).
- Key-abstractions table: `LoopGuard` row mentions carry buffer + `request_id` extraction.
- CHANGELOG under `## Unreleased` → `### Fixed`: three bullets (response-id correlation + bounded ring/overflow; fragmented reassembly + stream-end flush; honest limits). No version bump, no Gitea mention.

## Final verification (all observed)

- Targeted suites: `router_loop_guard_test.rb` 17/17 green; `router_test.rb` 93/93 green; `sse_test.rb` + `recorder_test.rb` green (combined run 56 runs, 676 assertions, 0 failures).
- Full suite `rake test` (Docker): `573 runs, 3269 assertions, 7 failures, 4 errors`. **All 11 are pre-existing frontend-build failures** (DashboardBuildTest ×8, MiddlewareTest ×1, ProxyTest ×2): `lib/citri/dashboard/build/index.html` is absent in the worktree (frontend not built). No router/loop-guard/recorder/sse failure. Caveat reported honestly; not caused by this phase.
- Static scope checks:
  - `grep @loop_guard_pending lib/citri/router.rb test/router_test.rb` → nothing.
  - `LOOP_GUARD_IDS_LIMIT` / `attribution` / `record_loop_guard_id` present in `router.rb`.
  - `def finish` / `request_id` / `@carry` / `on_id` present in `loop_guard.rb`.
  - Constants unchanged: `TOOL_WINDOW 10`, `TOOL_REPS 3`, `TEXT_WINDOW 24`, `TEXT_REPS 4`.
  - `git diff c341da9..HEAD -- frontend/` → empty.
  - `git status` clean.
- `git diff --stat c341da9..HEAD`: the six authorized files (`CHANGELOG.md`, `docs/ARCHITECTURE.md`, `lib/citri/router.rb`, `lib/citri/router/loop_guard.rb`, `test/router_loop_guard_test.rb`, `test/router_test.rb`) plus `.planning/phases/14-loop-guard-attribution/14-PLAN.md` (planner artifact, committed by the planner before execution — not part of executor scope).

## Deviations

1. Characterization test 14-01 test 3: RED WAS observable (failed on unmodified code) — recorded, not treated as a required RED signal.
2. Two GREEN-phase implementation bugs (carry reference aliasing; missing `return` on stop) fixed within 14-01 before commit; no scope change.
3. Two 14-02 test bodies needed `messages` to be fingerprintable by ingress (threshold-1 tests); test-side correction, not an implementation deviation.
4. Full-suite frontend-build caveat (11 failures) — pre-existing, environment-only; not repaired (frontend build out of scope).

## Next (PO gates)

- Merge `feat/phase14-loop-guard` → `dev` via PR (PO holds merge/PR/push gates).
- Optional: `docker compose`/frontend build to clear the 11 pre-existing build-test failures before milestone close.