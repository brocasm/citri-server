# Phase 15 — Settings batch atomicity : Context

date: 2027-01-01
source: PR #30 read-only audit (PO autonomy grant 2027-01-01)
audience: PM and future implementation planner/child

## Confirmed finding

`Server#persist_settings` calls `Config.set_key` sequentially for each submitted
key. `Config.set_key` is atomic **per key** (tmp file + rename), but the batch
is not: if the second or third key write fails, earlier keys are already written
to `server.conf` while the runtime state is unchanged, and the response is
`500 {"error":"conf_write_failed"}`. The loop-guard settings form saves three
fields (`loop_guard_enabled`, `loop_guard_threshold`, `loop_guard_similarity`)
in a single PUT, so a mid-batch failure produces a file that disagrees with the
runtime and with the client's expectation.

Existing coverage: `test/config_test.rb` covers single-key writer behavior only;
router tests inject a whole-callback failure; no test asserts partial-batch
failure semantics.

## Scope (locked)

- R-66: batch write path — either (a) stage all keys then commit atomically
  (single tmp + rename for the whole batch), or (b) explicit reconciliation with
  a truthful error contract (report which keys were written). Prefer (a); (b)
  only if (a) is blocked by the `Config` API shape.
- R-67: tests — multi-key failure leaves no partial file and unchanged runtime
  state; single-key atomicity preserved for the controls path; the loop-guard
  3-field PUT is covered end to end.

## Non-goals

- No changes to `Config.set_key` single-key semantics (already tested and used
  by controls).
- No settings UI changes; no new endpoints.
- No deploy, live verification, push, PR, merge, tag, release.

## Files (expected)

- `lib/citri/dashboard/config.rb`
- `lib/citri/dashboard/server.rb`
- `test/config_test.rb`, `test/server_test.rb`, `test/router_test.rb`

## Verification

Ruby via Docker `ruby:3.3` only; dependency-install failure is a blocker.
