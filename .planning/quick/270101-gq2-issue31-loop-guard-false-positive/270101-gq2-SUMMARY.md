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