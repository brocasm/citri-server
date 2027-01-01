# Phase 14 — Code Review (execute:post gate)

Reviewer: GSD code-review sub-agent (review-only)
Diff under review: `c341da9..ec49c14` — `lib/citri/router.rb`, `lib/citri/router/loop_guard.rb`,
`test/router_test.rb`, `test/router_loop_guard_test.rb`, `docs/ARCHITECTURE.md`, `CHANGELOG.md`.
Date: 2027-01-01

## Verdict: APPROVE WITH NOTES

No blockers. The implementation matches the locked design decisions (R-63/R-64/R-65) point
for point, RED evidence was independently reproduced against base code, and both changed
suites are green at HEAD in Docker `ruby:3.3`. Two WARNINGs (one repo hygiene, one honest
memory-bounds limit) and several INFO notes below; none block the phase merge gate.

## Reviewer verification performed (evidence)

1. **RED reproduction against base code**: created a temp worktree at `c341da9`, copied the
   new `test/router_loop_guard_test.rb` in, ran in Docker `ruby:3.3`:
   `17 runs, 89 assertions, 4 failures, 2 errors` — fragmented SSE tool / fragmented JSON tool
   / fragmented SSE text window all `Expected :stop, Actual :continue`; finish-flush test
   `Expected :continue, Actual :stop`; `NoMethodError request_id`; sink `ArgumentError`
   (no `on_id:` kwarg). **This independently confirms the SUMMARY's RED claims, including the
   characterization honesty note: 14-01 test 3 DID fail on unmodified code** (contingency in
   the plan was not needed).
2. **GREEN spot-check at HEAD** (Docker `ruby:3.3`, targeted, not a repeat of the PM's full
   4-suite run): `router_loop_guard_test.rb` 17/17 (109 assertions), `router_test.rb` 93/93
   (533 assertions), 0 failures.
3. **Static checks**: `@loop_guard_pending` absent from `lib/` and `test/` (grep empty);
   `prepare_loop_guard_request` has exactly one caller (`routed_forward`, router.rb:484);
   thresholds unchanged (`TOOL_WINDOW 10 / TOOL_REPS 3 / TEXT_WINDOW 24 / TEXT_REPS 4`,
   loop_guard.rb:18-21); `git diff c341da9..ec49c14 --stat` lists only the six authorized
   files + planning artifacts; frontend diff empty.
4. **Test-pass-against-old-code audit**: every new/rewritten test was traced against the
   base implementation. Interleaved A/B, no-id-leak, cap-overflow, streaming attribution,
   fragmented e2e, and the five 14-01 tests all fail on old code for the right reasons.
   The only new test that passes on old code is the acknowledged contract lock
   (`test_metrics_projection_marks_only_matching_guarded_request_and_live` — live id happens
   to match in its canned scenario), which the SUMMARY declares honestly with RED evidence
   delegated to tests 1–4. No undocumented pass-on-old-code test found.

## Findings

### BLOCKER

None.

### WARNING

**W1 — Uncommitted `Gemfile.lock` modification in the worktree (hygiene, not part of the diff).**
`git status` shows ` M Gemfile.lock` (gem version line `citri-server 0.1.6 → 0.1.15`), an
artifact of running `bundle install` in the worktree during verification. It is outside the
phase scope fence and must not ride along when this branch is merged.
Fix: `git checkout -- Gemfile.lock` in the worktree before the merge gate (PM action; no
commit needed).

**W2 — Carry buffer can hold an unbounded fragment until stream end (memory bound).**
`lib/citri/router/loop_guard.rb:131-150, 190-216`: `feed` appends every write to `@carry`;
a residual that starts with `{`/`[` and never parses is held forever. A stream that emits
JSON-looking bytes with no newline and never a complete frame grows `@carry` without limit
for the lifetime of the relay. Mitigations that keep this from being a BLOCKER: the
egress stream comes only from the trusted loopback engine (client input cannot enter the
response stream), and the forwarder's 60 s streaming read timeout / connection close
bounds the hold in practice. Honest limit, consistent with the locked contract ("held
until completed or stream end"), but worth a cheap cap.
Fix (optional, 3 lines): cap `@carry` at a sane bytesize (e.g. 1 MiB — larger than any real
chat frame); on overflow, treat the residual as plain text (process eagerly) and reset the
buffer. Can be deferred to a follow-up; does not block merge.

### INFO

**I1 — Pre-existing (out of scope): `LoopGuard::Ingress#check` window mutated without a lock**
across concurrent relay threads (`@loop_guard_ingress` is one shared instance for all
requests, loop_guard.rb:47-78). The ring added in this phase is properly mutex-guarded
(record_loop_guard_id router.rb:549-567, project_loop_guard :694-708, loop_guard_payload
:280-293 — no nested synchronize, no deadlock surface), but the ingress window predates
phase 14 and races the same way it did before. Suggest as a future hardening item, not
this phase.

**I2 — `loop_guard_payload` `attribution` fallback masks mutex failure (router.rb:284-291).**
The `rescue StandardError` inside the hash literal returns zeros if `synchronize` ever
raises, silently reporting `tracked: 0`. Mutex synchronize cannot realistically fail here;
the begin/rescue is defensive. Consistent with the codebase-wide rescue style; keep, or
drop the begin/rescue for a leaner shape (ponytail).

**I3 — `capture_id`'s `respond_to?(:request_id)` guard is dead in practice**
(loop_guard.rb:386) — the detector is always `LoopGuard::Egress`. Locked by the plan;
harmless. The near-vacuous assertion in the overflow test
(`assert(forwarder.calls.all? { |call| call[:path] == '/v1/chat/completions' })`,
router_test.rb:1459) is trivially true at that point (no `/metrics` call has happened);
deletable.

**I4 — Correctness traces that passed (for the record).**
- Interleaving semantics: `prepare_loop_guard_request` returns `[body, guarded]`
  (router.rb:501-510); the verdict rides to `guard_egress`, and `record_loop_guard_id` is
  invoked only from `guard_egress` (callable branch via `on_id`, router.rb:519-521; Array
  branch router.rb:532). `project_loop_guard` is projection-only — never adds, never
  consumes a counter. Next-live inference is structurally impossible now.
- First-id-wins: `Egress#extract` captures the first non-empty String `payload['id']`
  (loop_guard.rb:261-266); a synthetic error payload without `id` does not block capture
  of a later real id, and an id-less guarded response records nothing (test
  `test_guarded_response_without_id...` asserts `tracked: 0`).
- Stream-end flush: held JSON-looking fragment is flushed by `Egress#finish`
  (loop_guard.rb:144-152) and by `LoopGuardSink#finish` (:358-370) with the same synthetic
  stop sequence via shared `stop_stream!`; second `finish` is a no-op (`return nil if
  @stopped`). The `@carry.dup` before `clear` avoids the reference-aliasing bug the
  executor documented.
- Wire contract: `/metrics` shape unchanged (same `loop_guarded: true` boolean on `live`
  and `requests` rows, nothing top-level); `/control/status` `loop_guard` gains only the
  additive `attribution` key; both exact-hash status tests updated to the new shape.
  Frontend untouched; consumers read `=== true` — unaffected.
- Buffered path honesty: Array branch returns `result` unchanged even when stopped
  (router.rb:536) — annotate/detect only, as locked; streaming stop remains synthetic
  frames + relay close.
- Ring bounds: dedupe move-to-newest, shift oldest past 50, `overflow` increments per
  eviction, warn-once, all under the mutex; bytesize ≤ 256 guard rejects absurd ids.
- Docs: ARCHITECTURE.md states the guard is **not a hard stop** explicitly, documents the
  ring/attribution surface, the eager plain-text residual contract (including the
  split-inside-`data:`-prefix edge), and the absence of upstream cancellation. CHANGELOG
  sits under `## Unreleased → Fixed`, no version bump, no Gitea/private-infrastructure
  mention.

**I5 — Scope fences respected.** Only the six authorized files changed (plus planner-owned
`.planning/` artifacts); commits are atomic with explicit pathspecs matching the plan;
`14-PLAN.md`, `14-SUMMARY.md` treated as context, not review targets.

## Gate recommendation

Phase 14 is ready for the PO merge gate (`feat/phase14-loop-guard` → `dev` via PR). Resolve
W1 (revert `Gemfile.lock`) before merging; W2 can be a tracked follow-up.
