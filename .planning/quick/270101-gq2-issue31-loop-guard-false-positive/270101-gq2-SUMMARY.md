---
quick_id: 270101-gq2
slug: issue31-loop-guard-false-positive
status: complete
date: 2027-01-01
---

# Summary: issue31-loop-guard-false-positive

Fix for Gitea issue #31 "System loop guard" — false-positive ingress
detection + missing warning/triggered states. Branch `fix/issue31-loop-guard`
(base `origin/dev` 99c821a). TDD: RED watched first, then GREEN.

## What changed

1. **Tour-scoped ingress fingerprinting** (`lib/citri/router/loop_guard.rb`)
   — `Ingress#fingerprint` now selects only `user`/`assistant` messages and
   keeps the current turn: the last user message + the most recent assistant
   message before it (+ any assistant output after). System prompts,
   re-injected history and tool results no longer dominate Jaccard, which was
   the false-positive source. Jaccard + bounded window unchanged (ponytail:
   narrow the input, do not redesign). Degenerate case: no qualifying message
   → nil → no window entry, never guarded.

2. **warning/triggered states per mode** (`lib/citri/router/loop_guard.rb`)
   — `Ingress#state`: `idle` | `warning` (similar turn in window, not yet
   triggered) | `triggered`. `Egress#state`: `idle` | `triggered`. Both expose
   `mode` (`'ingress'`/`'egress'`). No new config surface.

3. **Observability** (`lib/citri/router.rb`) — `/control/status` payload gains
   `loop_guard: {enabled, ingress, egress}` via the existing merge chain; no
   new endpoint.

## Tests

- `test/router_loop_guard_test.rb`: 3 new tests (false positive, state/mode,
  degenerate no-qualifying-message). 10 runs / 52 assertions green.
- `test/router_test.rb`: new `/control/status` loop_guard test (idle → warning
  → triggered progression + egress triggered); two payload-shape tests updated
  for the new key. 6 loop-guard tests green.

## Verification (Docker ruby:3.3)

- Baseline (before change): `540 runs, 7 failures, 4 errors` — all frontend
  (`DashboardBuildTest` ×6, `MiddlewareTest` ×1, `ProxyTest` ×2), caused by
  missing `lib/citri/dashboard/build/index.html` in the worktree. Known caveat.
- After: `544 runs, 7 failures, 4 errors` — identical failure list, +4 new
  passing tests. No regressions.

## Gray zones arbitrated

- Egress has no intermediate warning state: its detectors trip discretely
  (consecutive tools / repeated window); "monitored, not yet triggered" is only
  meaningful for the ingress similarity window. Documented in code comment.
- "Current turn" = last user message + preceding assistant message, not a
  turn-boundary protocol (the request body has no turn markers).

## Gates

No push, no PR, no merge, no tag. CHANGELOG.md untouched. PO holds delivery gates.

## Post-execution review gates (2027-01-01)

Independent plan-check + review + verification run post-execution:
see `270101-gq2-REVIEW.md` and `270101-gq2-VERIFICATION.md`.

- Verdict: **READY-WITH-FIXES**. Critical finding: `/control/status`
  `loop_guard.egress` always reports `idle` — `guard_egress` feeds a fresh
  per-request detector and never propagates state to `@loop_guard_egress`
  (router.rb:73/278/499); the payload test bypasses the wiring via
  `instance_variable_get`. Fix decided by PM/PO. Warning: ingress `triggered`
  is not latched (semantics decision). Lean: `mode` methods + Egress `@state`
  writes are dead code (−8 lines).
- Verification: baseline (origin/dev) `540 runs, 7 failures, 4 errors` vs
  HEAD `544 runs, 7 failures, 4 errors` — identical failure list (all
  pre-existing frontend-build). Targeted loop-guard tests green. RED
  demonstrated by running HEAD tests against the origin/dev lib.
- Security pass: no new attack surface (constant annotation message, bounded
  windows, per-request egress detector, no client-crafted cross-request
  effects).

## Review fixes (2027-01-01, commit 270e41d)

PO chose option (a): fix findings 1 + 2 before merge. TDD RED→GREEN again.

- **Finding 1 (critical, egress never observable)**: kept the per-request
  detector (correct for concurrency); added `Egress#mark_stopped` and an
  optional `observer` to `LoopGuardSink` — the sink reports a real stream stop
  to `@loop_guard_egress`, and the non-streaming branch calls
  `mark_stopped` on detection. `/control/status` now reflects egress triggers
  driven by real forwarded responses. The masking test (`instance_variable_get`
  poke) was replaced by `test_control_status_egress_state_reflects_a_real_
  forwarded_stream_stop` (drives a repeated tool-call SSE stream, asserts
  `[DONE]` frame + `egress: triggered` on `/control/status`).
- **Finding 2 (PO decision: LATCH)**: ingress `triggered` now latches — once
  fired it stays `triggered` until `reset`; differing turns no longer walk the
  state down. Covered by `test_triggered_state_latches_per_mode` (ingress +
  egress latch semantics).
- Adjacent cleanup (review finding 5, ponytail): dropped the two dead `@state`
  writes in `Egress` (`initialize`/`reset`) — `Egress#state` derives solely
  from `@stopped`. `mode` methods kept (not in scope).
- Full suite (Docker ruby:3.3, with the gitignored dashboard build dir present
  in both worktrees — identical conditions on both sides):
  - baseline origin/dev: `540 runs, 3181 assertions, 0 failures, 0 errors`
  - HEAD after fix: `546 runs, 3229 assertions, 0 failures, 0 errors`
  - +6 runs / +48 assertions = the new passing tests; the 7 failures +
    4 errors of the earlier runs were purely the missing frontend build
    asset, not regressions.
- No push, no PR, no merge, no tag.