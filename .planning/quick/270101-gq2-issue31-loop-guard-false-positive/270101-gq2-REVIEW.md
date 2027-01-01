---
quick_id: 270101-gq2
slug: issue31-loop-guard-false-positive
reviewed_at: 2027-01-01
scope: git diff origin/dev..HEAD (lib/citri/router.rb, lib/citri/router/loop_guard.rb, test/router_loop_guard_test.rb, test/router_test.rb)
depth: quick (diff-scoped, connected-code read)
verdict: READY-WITH-FIXES
---

# Review: issue31-loop-guard-false-positive

## What this change does

Narrows the ingress loop-guard fingerprint to the current turn (last user
message + the most recent assistant message before it, plus trailing assistant
output) so re-injected history/system prompts no longer dominate the Jaccard
similarity — the issue #31 false-positive source. Adds per-mode `state`
(idle/warning/triggered) and exposes `loop_guard: {enabled, ingress, egress}`
on the existing `/control/status` payload. Tests follow TDD (RED evidence in
270101-gq2-VERIFICATION.md).

## Findings (severity-ranked)

### Critical

**1. `/control/status` reports egress as always `idle` — the state is never propagated** (CONFIRMED, was flagged by PM)
- Evidence: `lib/citri/router.rb:73` creates `@loop_guard_egress` once at init;
  `lib/citri/router.rb:499` (`guard_egress`) creates a fresh local
  `detector = LoopGuard::Egress.new` per request and feeds *that* —
  `@loop_guard_egress` is never fed; `lib/citri/router.rb:278` reads
  `@loop_guard_egress.state` → constant `'idle'`.
- Impact: the issue-#31 observability requirement ("triggered once fired",
  per mode) is not met for egress. The dashboard/operator would never see an
  egress trigger.
- Note: the per-request fresh detector is pre-existing (origin/dev:487) and is
  the right call for concurrency (no shared state across simultaneous
  streams); the bug is only that the *new* payload reads an instance that
  nothing writes.
- Test masks it: `test/router_test.rb:1286` feeds
  `server.instance_variable_get(:@loop_guard_egress)` directly, so the test
  passes while the production wiring is broken.
- Fix (smallest): keep the per-request detector; when it stops, propagate the
  fact to the router-level instance — e.g. add a 2-line `Egress#mark_stopped`
  (`@stopped = true`) and call it from `guard_egress` wherever
  `detector.feed(...) == :stop` or the `LoopGuardSink` raises `Stopped`
  (inside the streaming proc, so lazy bodies report too). No design change.

### Warning

**2. Ingress `triggered` is transient, not latched** (`lib/citri/router/loop_guard.rb:77`)
- `@state = guarded ? 'triggered' : (similars.positive? ? 'warning' : 'idle')`
  recomputed every check. After a trigger, one differing turn (or threshold
  differing turns, as the bounded window shifts) walks the state back down to
  idle. Issue #31 wording is "triggered once fired", which reads as a latched
  state until reset.
- Not a correctness bug in guarding itself (the guard still fires on the
  offending turn); it is a reporting-semantics question.
- Fix if latching is wanted: `@state = 'triggered' if guarded` and never
  downgrade outside `reset`. One line. **Decision for PM/PO** — the current
  test (`test_ingress_reports_idle_warning_and_triggered_per_mode`) only
  asserts the consecutive progression, so it passes either way.

**3. Payload test pokes internals instead of driving the real path** (`test/router_test.rb:1286`)
- Feeding `@loop_guard_egress` via `instance_variable_get` proves the payload
  plumbing but not the wiring (which is broken — finding 1). After fixing
  finding 1, drive egress state through an actual forwarded response
  (`guard_egress` on a repeated tool-call stream), then assert on
  `/control/status`.

### Info / lean (ponytail)

**4. `mode` methods are dead code in production** (`lib/citri/router/loop_guard.rb:90`, `:151`)
- Both `Ingress#mode` and `Egress#mode` return constants and are called only
  by tests; `loop_guard_payload` hardcodes the `'ingress'`/`'egress'` keys.
  Either delete both methods and their assertions (−6 lines) or use them in
  the payload. Not blocking.
- **5. Dead `@state` writes in `Egress`** (`lib/citri/router/loop_guard.rb:115`, `:141`)
- `Egress#state` derives solely from `@stopped` (`:146-148`); the
  `@state = 'idle'` assignments in `initialize` and `reset` are never read.
  Delete both (−2 lines). Not blocking.

## Security pass

No new attack surface found:
- `annotate` appends a *constant* system message (`LOOP_MESSAGE`); no
  user-controlled content is echoed into the forwarded prompt → no injection
  via the new path.
- `LoopGuardSink#write` emits only a constant `finish_reason: stop` frame and
  `[DONE]` on trigger; no content is fabricated from request data.
- Egress/ingress windows are strictly bounded (TOOL_WINDOW 10, TEXT_WINDOW×
  TEXT_REPS = 96 tokens; ingress window ≤ threshold entries) → no unbounded
  memory growth from adversarial input.
- A client can only trip the egress stop on its *own* stream (per-request
  detector) — self-limiting, no cross-tenant DoS. Forcing repeated identical
  turns to trip ingress costs the client its own requests; the guard's
  response is annotation, not stream termination.
- Fingerprint tokens via `/\w+/` on server-parsed text; no regex DoS (no
  backtracking patterns), no secrets in state.

Pre-existing, noted for the record (outside this diff, adjacent to finding 1):
- `guard_egress` non-streaming path never actually stops the response — both
  branches return the same `result` (`lib/citri/router.rb:506-512`); it only
  warns. Out of this task's scope.
- `@loop_guard_ingress` window is mutated without a lock; under concurrent
  requests the count can race benignly. Pre-existing.

## Over-engineering check

None. The change narrows the fingerprint input and adds a state accessor —
the ponytail-correct shape. Only the dead-code items above (−8 lines possible).

## Plan-check (Gate 1, post-hoc advisory)

- Plan Task 1 (turn-scoped fingerprinting): delivered as described; the
  slice from the assistant-before-last-user through end-of-array matches the
  plan's "assistant message before it (and any assistant output after it)".
  Degenerate no-qualifying-message → nil → no window entry: implemented and
  tested (`test_ingress_with_no_qualifying_turn_message_does_not_guard`).
- Plan Task 2 (states): delivered; egress-has-no-warning gray zone arbitrated
  and documented in code comment + SUMMARY. Matches plan's "no new config
  surface".
- Plan Task 3 (observability): payload shape and merge convention match the
  plan; **but the underlying egress wiring is broken (finding 1)** — the plan's
  done-criterion "payload test green" was met by a test that bypasses the
  real path. Real drift: no. Missing requirement coverage: yes, for egress.
- Verdict: plan describes the delivered work; done-criteria formally met; no
  blocker from the plan-check itself.

## Verdict

**READY-WITH-FIXES.** Finding 1 (egress state never propagates) should be
fixed before merge — it defeats the observability requirement this task
delivers for egress mode; it is a small, contained fix. Finding 2 (latching)
is a PM/PO semantics decision. Findings 3-5 follow from or are cosmetic.
Nothing blocks on security grounds.
