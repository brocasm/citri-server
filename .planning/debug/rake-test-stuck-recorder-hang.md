---
status: resolved
trigger: "Bug ? stuck ? cf agent-doctrine you have to run au gsd-debug"
created: 2026-12-31
updated: 2026-12-31
---

# Debug: rake test stuck / recorder_test hangs

## Symptoms

- Expected: `docker run --rm -v "$PWD":/src -w /src citri-ruby-test:latest rake test` completes (Phase 12 task 12-12 full Ruby gate).
- Actual: `rake test` exceeded 300 s and was killed by the tool timeout with no summary. Individual files run, but the full suite does not finish.
- Error messages:
  - `test/recorder_test.rb` under `timeout 120` printed 14 dots then hung (exit 124, no summary).
  - 4 `SseTest` failures recur across suites (all four are the same 4 tests): `test_stream_keepalive_comment_after_idle` (Expected 10.05... to be < 2.0), `test_body_exits_on_recorder_close`, `test_body_exit_is_not_a_keepalive_timeout` (both "body did not exit within 1s of close"), `test_slow_subscriber_does_not_block_observer`.
  - One stray `citri-ruby-test` Docker container was left running after a timed-out combined run and had to be killed.

## Root cause (confirmed by reproduction, 2026-12-31)

**One cause, all symptoms:** test containers have **no outbound network**, and `Recorder#snapshot` performs live rubygems.org update checks for 2 gems (`citri` + `citri-server`) through the hardened `Citri::Dashboard::RubyGems.get` client (`lib/citri/dashboard/rubygems.rb`), which has `open_timeout: 5, read_timeout: 5`. Verified inside the container: `Net::HTTP.start("rubygems.org", 443, open_timeout: 5)` → `Net::OpenTimeout` after exactly **5.02 s**. Two checks per snapshot → **10.03 s per first snapshot call** (TTL cache is per-Recorder instance, and every test builds a fresh Recorder/Middleware, so no test reuses a warm cache).

Symptom mapping:

1. **`recorder_test.rb` "hang"** — not a hang: 40 tests, nearly every one calls `snapshot` → ~10 s each → ~400 s total. Confirmed by isolated runs (single test `test_start_sets_live_prefill_state`: 10.003 s; 6 tests: 40.009 s — exactly 10 s each) and by earlier executor logs (20/23 dots at 180 s kill). 14 dots in 120 s ≈ 8.6 s/test, consistent.
2. **SseTest quartet** — all four tests touch the first snapshot of a stream body / emit thread:
   - `test_stream_keepalive_comment_after_idle`: elapsed 10.05 s (snapshot before keepalive) vs `< 2.0` assertion.
   - `test_body_exits_on_recorder_close` / `test_body_exit_is_not_a_keepalive_timeout`: body thread is inside the 10 s snapshot network call when `recorder.close` fires → `thread.join(1)` fails.
   - `test_slow_subscriber_does_not_block_observer`: the "observer" thread calls `recorder.snapshot` directly, which blocks 10 s → `finished.pop(timeout: 2)` fails.
   - The quartet recurs in 5 suites because `router_test.rb`, `proxy_test.rb`, `publisher_test.rb`, `router_session_test.rb` all `require_relative 'sse_test'` (for `FakeStream`), re-running SseTest each time → ~20 recurring failures inflating the full suite.
3. **Full `rake test` > 300 s** — recorder (~400 s) + 5×SseTest network stalls (+~200 s) + other suites exceeded the tool timeout; the killed runs also left the stray container.
4. **Pre-existing, not Phase 12** — the baseline stash run (before 12-10) showed the same quartet, consistent: the tests never stubbed `rubygems_http_get` (the injectable seam exists — see `test/info_test.rb` `info_recorder` — but only info tests used it).

## Fix (committed)

- Commit `797e1d8` on `dev`: `fix(test): stub Net::HTTP.start for non-loopback hosts in test_helper` — test-only, no production change.
- `test/test_helper.rb` now stubs `Net::HTTP.start` (aliased original kept as `__citri_test_real_start`): non-loopback hosts raise `Net::OpenTimeout` immediately (the exact production no-network failure path; `Recorder` rescues it into all-nil update status); loopback hosts (`127.0.0.1`, `localhost`, `::1`) pass through to the real client so `ServerServeMonolithTest` local-server tests keep working. Tests that double `Net::HTTP.start` (rubygems redirect/allowlist tests in `updater_test.rb`/`info_test.rb`) capture the stub as their `original` and restore it unchanged.

### Iterations (for the record)

1. First attempt stubbed `Citri::Dashboard::RubyGems.get` directly → broke 5 tests that unit-test `RubyGems.get` itself via `Net::HTTP.start` doubles (updater_test ×2, info_test ×3).
2. Second attempt stubbed `Net::HTTP.start` unconditionally → broke 3 `ServerServeMonolithTest` tests that hit a real loopback server.
3. Final: loopback-passthrough stub → full suite green.

## Verification (all run, not claimed)

- RED reproduction of quartet: `ruby -Ilib -Itest test/sse_test.rb --name /quartet-regex/` → 4 runs, 4 failures, 14.09 s (matches debug file exactly).
- GREEN quartet: 4 runs, 0 failures, **0.086 s**.
- `test/recorder_test.rb` full: 40 runs, 0 failures, **0.2 s** (was ~400 s / apparent hang).
- Full `rake test` twice: **539 runs, 3170 assertions, 0 failures, 0 errors, 0 skips** in **~78 s** each (was > 300 s timeout). Under the Phase 12 gate.
- Working tree after commit: only the pre-existing uncommitted `CHANGELOG.md` (task 12-12 edit, untouched) and `.pi/`.

## Remaining notes

- Full suite at ~78 s is well under the 300 s gate, but it is dominated by real-time waits elsewhere (server tests spawning processes). If a future gate needs more headroom, the lever is the SseTest re-run across 5 files via `require_relative 'sse_test'` (dedupe or extract `FakeStream` to `test/support/`).
- The `stray Docker container` symptom is a byproduct of killed timed-out runs; with a 78 s suite it should not recur.
- No production code changed; no push/PR (PO gates). CHANGELOG entry left to the executor's task 12-12 edit.
